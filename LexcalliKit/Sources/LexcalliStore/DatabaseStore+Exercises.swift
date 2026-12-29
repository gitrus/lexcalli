import Foundation
import GRDB
import LexcalliCore

extension DatabaseStore {
    /// The Mixed unlock rule, shared by the deck summaries and by opening a Mixed session.
    /// `deckIDExpression` is `deck.id` inside the summaries query, or `?` for a bound deck ID (bound twice).
    static func deckHasSavedCardReviewSQL(deckIDExpression: String) -> String {
        """
        (
            -- Reviewed in a session on this deck. Going by the session keeps the unlock if a note later moves.
            EXISTS (
                SELECT 1 FROM practice_session
                JOIN practice_session_deck ON practice_session_deck.session_id = practice_session.id
                JOIN card_review_event ON card_review_event.practice_session_id = practice_session.id
                LEFT JOIN practice_session_item ON practice_session_item.session_id = practice_session.id
                    AND practice_session_item.note_id = card_review_event.note_id
                WHERE practice_session_deck.deck_id = \(deckIDExpression)
                    AND (practice_session.mix_id IS NULL OR practice_session_item.deck_id = practice_session_deck.deck_id)
            )
            -- Imported history has no session, so it counts for the note's current deck.
            OR EXISTS (
                SELECT 1 FROM note
                JOIN card_review_event ON card_review_event.note_id = note.id
                WHERE note.deck_id = \(deckIDExpression) AND card_review_event.practice_session_id IS NULL
            )
        )
        """
    }

    static func deckHasSavedCardReview(_ deck: Deck.ID, _ db: Database) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT \(deckHasSavedCardReviewSQL(deckIDExpression: "?"))", arguments: [deck, deck]) ?? false
    }

    public func record(_ event: ExerciseEvent) async throws -> RecordOutcome {
        let payload = try ExerciseEventPayload(event).encoded()
        return try await writer.write { db in
            if try CardReviewEventRecord.exists(db, key: event.id) {
                throw ReviewStoreError.idempotencyConflict(event.id)
            }
            if let saved = try Row.fetchOne(
                db, sql: "SELECT payload, grade FROM exercise_event WHERE idempotency_key = ?",
                arguments: [event.id])
            {
                guard (saved["payload"] as Data) == payload, (saved["grade"] as Int?) == event.grade?.rawValue else {
                    throw ReviewStoreError.idempotencyConflict(event.id)
                }
                return .alreadyRecorded
            }
            guard let session = try Self.fetchSession(event.sessionID, db) else {
                throw ReviewStoreError.unknownSession(event.sessionID)
            }
            guard session.status == .open else { throw ReviewStoreError.sessionNotOpen(session.id) }
            let target = event.attempt.cardID
            let deckID: Deck.ID
            switch session.source {
            case .deck(let id): deckID = id
            case .mix:
                guard let item = try Self.mixItem(for: target.noteID, in: session.id, db) else {
                    throw ReviewStoreError.cardNotInSessionDeck(target)
                }
                guard item.exercisesUnlocked else { throw ReviewStoreError.invalidExercise(event.id) }
                try Self.requireUnansweredMixItem(item, in: session.id, db)
                deckID = item.deckID
            }
            var noteIDs = Set(
                try UUID.fetchAll(db, sql: "SELECT id FROM note WHERE deck_id = ?", arguments: [deckID]))
            if case .mix = session.source { noteIDs.insert(target.noteID) }
            try event.validate(in: session, noteIDs: noteIDs)
            try db.execute(
                sql: """
                    INSERT INTO exercise_event
                    (idempotency_key, practice_session_id, note_id, direction, answered_at, payload, grade)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    event.id, event.sessionID, event.attempt.cardID.noteID, event.attempt.cardID.direction.rawValue,
                    event.answeredAt.milliseconds, payload, event.grade?.rawValue,
                ])
            return .recorded
        }
    }

    public func exerciseEvents(in session: PracticeSession.ID) async throws -> [ExerciseEvent] {
        try await writer.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT payload, grade FROM exercise_event WHERE practice_session_id = ?
                    ORDER BY answered_at, idempotency_key
                    """,
                arguments: [session]
            ).map { row in
                let grade = try (row["grade"] as Int?).map { raw in
                    guard let grade = ExerciseGrade(rawValue: raw) else {
                        throw StoreError.corruptRow("exercise_event")
                    }
                    return grade
                }
                return try ExerciseEventPayload.event(from: row["payload"], grade: grade)
            }
        }
    }
}

import Foundation
import GRDB
import LexcalliCore

extension DatabaseStore {
    public func mixes() -> AsyncThrowingStream<[PracticeMix], any Error> {
        observe { database in
            try Row.fetchAll(database, sql: "SELECT id, name FROM practice_mix ORDER BY name, id").map { row in
                let id: PracticeMix.ID = row["id"]
                return PracticeMix(id: id, name: row["name"], deckIDs: try Self.mixDeckIDs(id, database))
            }
        }
    }

    public func save(_ mix: PracticeMix) async throws {
        guard mix.isValid else { throw PracticeMixError.invalidMix }
        try await writer.write { database in
            let oldOrder = try Self.mixDeckIDs(mix.id, database)
            let oldCursor = try Self.mixCursor(mix.id, database)
            let next =
                PracticeMixQueue.rotated(oldOrder, startingAt: oldCursor).first(where: mix.deckIDs.contains)
                ?? mix.deckIDs.first
            try database.execute(
                sql: """
                    INSERT INTO practice_mix (id, name, next_deck_id) VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, next_deck_id = excluded.next_deck_id
                    """, arguments: [mix.id, mix.trimmedName, next])
            try database.execute(sql: "DELETE FROM practice_mix_deck WHERE mix_id = ?", arguments: [mix.id])
            for (position, deckID) in mix.deckIDs.enumerated() {
                try database.execute(
                    sql: "INSERT INTO practice_mix_deck (mix_id, deck_id, position) VALUES (?, ?, ?)",
                    arguments: [mix.id, deckID, position])
            }
        }
    }

    public func openMixSession(
        _ id: PracticeSession.ID, mix mixID: PracticeMix.ID, mode: PracticeMode, at date: Date
    ) async throws -> OpenedSession {
        try await writer.write { [projector, mixConfiguration] database in
            if let session = try Self.fetchSession(id, database) {
                guard session.status == .open else { throw ReviewStoreError.sessionNotOpen(id) }
                guard session.source == .mix(mixID), session.mode == mode else {
                    throw ReviewStoreError.incompatibleSession(id)
                }
                let repair = ProjectionReport(needsRecalculation: try Self.pendingRepairs(database))
                return try Self.openedMix(session, recovered: repair, database)
            }

            let report = try Self.recoverSessions(at: date, projector: projector, database)
            let members = try Self.mixDeckIDs(mixID, database)
            guard !members.isEmpty else { throw PracticeMixError.missingMix }
            let cursor = try Self.mixCursor(mixID, database)
            let pending = Set(report.needsRecalculation + report.failedCards)
            let ordered = PracticeMixQueue.rotated(members, startingAt: cursor)
            let session = PracticeSession(id: id, source: .mix(mixID), mode: mode, openedAt: date)
            try Self.freezeMixSelection(
                in: session, deckIDs: ordered, pending: pending, configuration: mixConfiguration, database)
            return try Self.openedMix(session, recovered: report, database)
        }
    }

    private static func freezeMixSelection(
        in session: PracticeSession, deckIDs: [Deck.ID], pending: Set<Card.ID>,
        configuration: PracticeMixConfiguration, _ database: Database
    ) throws {
        let candidates = try deckIDs.compactMap { deckID -> PracticeMixQueue.MemberQueue? in
            let archived = try Bool.fetchOne(
                database, sql: "SELECT is_archived FROM deck WHERE id = ?", arguments: [deckID])
            guard archived == false else { return nil }
            let cards = try dueQueue(in: deckID, at: session.openedAt, pending: pending, database)
            let unlocked = try session.mode == .mixed && deckHasSavedCardReview(deckID, database)
            return PracticeMixQueue.MemberQueue(deckID: deckID, cards: cards, exercisesUnlocked: unlocked)
        }
        var random = SystemRandomNumberGenerator()
        let (counts, selected, firstDeferredPosition) = PracticeMixQueue.select(
            from: candidates, configuration: configuration, using: &random)
        try PracticeSessionRecord(session, firstDeferredPosition: firstDeferredPosition).insert(database)
        for (index, candidate) in candidates.enumerated() {
            try database.execute(
                sql: """
                    INSERT INTO practice_session_deck
                        (session_id, deck_id, position, eligible_count, planned_count, exercises_unlocked)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    session.id, candidate.deckID, index, candidate.cards.count, counts[index],
                    candidate.exercisesUnlocked,
                ])
        }
        for (position, item) in selected.enumerated() {
            try database.execute(
                sql: """
                    INSERT INTO practice_session_item (session_id, deck_id, position, note_id, direction)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [session.id, item.deckID, position, item.cardID.noteID, item.cardID.direction.rawValue])
        }
    }

    private static func openedMix(
        _ session: PracticeSession, recovered: ProjectionReport, _ database: Database
    ) throws -> OpenedSession {
        // A note re-saved into another deck since the round froze leaves the round, as its frozen deck lacks it.
        let skipped = try answeredNotes(in: session.id, database).union(
            UUID.fetchAll(
                database,
                sql: """
                    SELECT item.note_id FROM practice_session_item item JOIN note ON note.id = item.note_id
                    WHERE item.session_id = ? AND note.deck_id != item.deck_id
                    """, arguments: [session.id]))
        let items = try mixItems(in: session.id, database).filter { !skipped.contains($0.cardID.noteID) }
        return OpenedSession(session: session, items: items, recovered: recovered)
    }

    static func mixItem(
        for noteID: Note.ID, in sessionID: PracticeSession.ID, _ database: Database
    ) throws -> SessionQueueItem? {
        try mixItems(in: sessionID, database).first { $0.cardID.noteID == noteID }
    }

    private static func mixItems(in sessionID: PracticeSession.ID, _ database: Database) throws -> [SessionQueueItem] {
        try Row.fetchAll(
            database,
            sql: """
                SELECT item.note_id, item.direction, item.deck_id, member.exercises_unlocked
                FROM practice_session_item item JOIN practice_session_deck member USING (session_id, deck_id)
                WHERE item.session_id = ? ORDER BY item.position
                """, arguments: [sessionID]
        ).map { row in
            SessionQueueItem(
                cardID: try Card.ID(row: row), deckID: row["deck_id"],
                exercisesUnlocked: row["exercises_unlocked"])
        }
    }

    static func requireUnansweredMixItem(
        _ item: SessionQueueItem, in sessionID: PracticeSession.ID, _ database: Database
    ) throws {
        if try answeredNotes(in: sessionID, database).contains(item.cardID.noteID) {
            throw ReviewStoreError.mixItemAlreadyAnswered(item.cardID)
        }
    }

    /// Advance once on finish or recovery, using saved answers (not shuffled presentation order).
    static func advanceMixCursor(after sessionID: PracticeSession.ID, _ database: Database) throws {
        guard let session = try PracticeSessionRecord.fetchOne(database, key: sessionID), let mixID = session.mixID
        else { return }
        let members = try mixDeckIDs(mixID, database)
        let answered = try answeredNotes(in: sessionID, database)
        let credited = Set(
            try mixItems(in: sessionID, database)
                .filter { answered.contains($0.cardID.noteID) }.map(\.deckID))
        let considered = try Row.fetchAll(
            database,
            sql: """
                SELECT deck_id, planned_count FROM practice_session_deck
                WHERE session_id = ? ORDER BY position
                """, arguments: [sessionID]
        ).map { row in (id: row["deck_id"] as Deck.ID, planned: row["planned_count"] as Int) }
        guard
            let next = PracticeMixQueue.nextDeck(
                after: considered, firstDeferredPosition: session.firstDeferredPosition,
                credited: credited, currentMembers: members)
        else { return }
        try database.execute(sql: "UPDATE practice_mix SET next_deck_id = ? WHERE id = ?", arguments: [next, mixID])
    }

    private static func mixDeckIDs(_ mixID: PracticeMix.ID, _ database: Database) throws -> [Deck.ID] {
        try UUID.fetchAll(
            database,
            sql: "SELECT deck_id FROM practice_mix_deck WHERE mix_id = ? ORDER BY position", arguments: [mixID])
    }

    private static func mixCursor(_ mixID: PracticeMix.ID, _ database: Database) throws -> Deck.ID? {
        try UUID.fetchOne(database, sql: "SELECT next_deck_id FROM practice_mix WHERE id = ?", arguments: [mixID])
    }

}

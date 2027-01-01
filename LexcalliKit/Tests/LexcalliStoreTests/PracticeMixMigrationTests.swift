import Foundation
import GRDB
import LexcalliCore
import Testing

@testable import LexcalliStore

struct PracticeMixMigrationTests {
    @Test(arguments: ["v3-deck-archive", "v4-practice-mixes"])
    func upgradesWithAnOpenSessionBothLogsAndImportedHistory(_ schema: String) async throws {
        // Given an older library with an ended session, an open one, imported history and an ungraded exercise
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "Lexcalli.sqlite")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deck = Deck(
            name: "Greek", termLanguage: .init(identifier: "el"), meaningLanguage: .init(identifier: "en"),
            notes: [Note(term: "λέξη", meaning: "word"), Note(term: "δέντρο", meaning: "tree")])
        let endedID = UUID()
        let openID = UUID()
        let first = deck.notes[0].cards[0].id
        let second = deck.notes[1].cards[0].id
        let reviewed = CardReviewEvent(sessionID: endedID, cardID: first, rating: .good, answeredAt: now)
        let imported = CardReviewEvent(
            sessionID: nil, cardID: deck.notes[0].cards[1].id, rating: .easy, answeredAt: now)
        let pending = CardReviewEvent(sessionID: openID, cardID: second, rating: .good, answeredAt: now)
        let prompt = try #require(WritingExercise().prompt(for: deck.notes[0]))
        let exercise = ExerciseEvent(
            idempotencyKey: UUID(), sessionID: openID, answeredAt: now,
            attempt: .writing(prompt: prompt, response: deck.notes[0].term), grade: nil)
        let payload = try ExerciseEventPayload(exercise).encoded()

        let previous = try DatabaseQueue(path: url.path(), configuration: DatabaseStore.configuration)
        try DatabaseMigrator.lexcalli.migrate(previous, upTo: "v3-deck-archive")
        let projection = try await previous.write { database in
            try DatabaseStore.save(deck, at: now, database)
            try database.execute(
                sql: """
                    INSERT INTO practice_session (id, deck_id, opened_at, ended_at, mode)
                    VALUES (?, ?, ?, ?, 0), (?, ?, ?, NULL, 1)
                    """,
                arguments: [endedID, deck.id, now.milliseconds, now.milliseconds, openID, deck.id, now.milliseconds])
            for event in [reviewed, imported, pending] { try CardReviewEventRecord(event).insert(database) }
            try database.execute(
                sql: """
                    INSERT INTO exercise_event (idempotency_key, practice_session_id, note_id, direction, answered_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    exercise.id, openID, prompt.cardID.noteID, prompt.cardID.direction.rawValue,
                    now.milliseconds, payload,
                ])
            for event in [reviewed, imported] {
                let initial = try #require(try DatabaseStore.fetchProjection(event.cardID, database))
                let projected = try Projector().project(initial, observations: [SchedulingObservation(event)])
                try DatabaseStore.saveProjection(projected, database)
            }
            return try DatabaseStore.fetchProjection(first, database)
        }
        if schema == "v4-practice-mixes" { try DatabaseMigrator.lexcalli.migrate(previous, upTo: schema) }
        try previous.close()

        // When
        let upgraded = try DatabaseStore.open(at: url)

        // Then sessions, both logs and scheduling are kept, and the exercise stays ungraded
        try await upgraded.writer.read { database in try database.checkForeignKeys() }
        #expect(try await upgraded.session(endedID)?.source == .deck(deck.id))
        #expect(try await upgraded.session(openID)?.status == .open)
        #expect(try await upgraded.session(openID)?.mode == .mixed)
        #expect(try await upgraded.reviewEvents(of: first) == [reviewed])
        #expect(try await upgraded.reviewEvents(of: imported.cardID) == [imported])
        #expect(try await upgraded.exerciseEvents(in: openID) == [exercise])
        try await upgraded.writer.read { db in
            let row = try #require(try Row.fetchOne(db, sql: "SELECT payload, grade FROM exercise_event"))
            #expect((row["payload"] as Data) == payload)
            #expect((row["grade"] as Int?) == nil)
        }
        #expect(try await upgraded.projection(of: first) == projection)

        // When
        let oldEasyProjection = try await upgraded.projection(of: imported.cardID)
        let newSession = try await upgraded.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)

        // Then the open session's card review is scheduled, but not its exercise
        #expect(newSession.recovered.endedSessions == [openID])
        #expect(newSession.recovered.projectedCards == [second])
        #expect(!newSession.recovered.needsRepair)

        // Then an old Easy review still replays as Easy
        #expect(try await upgraded.recalculate(imported.cardID) == oldEasyProjection)
        try upgraded.close()

        // Then the snapshot keeps the older schema
        let snapshot = try DatabaseQueue(path: DatabaseStore.snapshotURL(for: url).path())
        try await snapshot.read { db in
            let exerciseColumns = try db.columns(in: "exercise_event")
            let sessionColumns = try db.columns(in: "practice_session")
            #expect(exerciseColumns.allSatisfy { $0.name != "grade" })
            #expect(sessionColumns.contains { $0.name == "deck_id" } == (schema == "v3-deck-archive"))
        }
        try snapshot.close()
    }
}

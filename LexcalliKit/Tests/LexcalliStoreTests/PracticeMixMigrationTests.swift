import Foundation
import GRDB
import LexcalliCore
import Testing

@testable import LexcalliStore

struct PracticeMixMigrationTests {
    @Test func upgradesV3WithAnOpenSessionBothLogsAndImportedHistory() async throws {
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
            sessionID: nil, cardID: deck.notes[0].cards[1].id, rating: .good, answeredAt: now)
        let pending = CardReviewEvent(sessionID: openID, cardID: second, rating: .good, answeredAt: now)
        let prompt = try #require(WritingExercise().prompt(for: deck.notes[0]))
        let exercise = ExerciseEvent(
            sessionID: openID, answeredAt: now, attempt: .writing(prompt: prompt, response: deck.notes[0].term))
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
            _ = try DatabaseStore.project([first, imported.cardID], projector: Projector(), database)
            return try DatabaseStore.fetchProjection(first, database)
        }
        try previous.close()

        let upgraded = try DatabaseStore.open(at: url)
        try await upgraded.writer.read { database in try database.checkForeignKeys() }
        #expect(try await upgraded.session(endedID)?.source == .deck(deck.id))
        #expect(try await upgraded.session(openID)?.status == .open)
        #expect(try await upgraded.session(openID)?.mode == .mixed)
        #expect(try await upgraded.reviewEvents(of: first) == [reviewed])
        #expect(try await upgraded.reviewEvents(of: imported.cardID) == [imported])
        #expect(try await upgraded.exerciseEvents(in: openID) == [exercise])
        #expect(try await upgraded.projection(of: first) == projection)
        let newSession = try await upgraded.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        #expect(newSession.recovered.endedSessions == [openID])
        #expect(newSession.recovered.projectedCards == [second])
        try upgraded.close()

        let snapshot = try DatabaseQueue(path: DatabaseStore.snapshotURL(for: url).path())
        #expect(try await snapshot.read { try $0.columns(in: "practice_session").contains { $0.name == "deck_id" } })
        try snapshot.close()
    }
}

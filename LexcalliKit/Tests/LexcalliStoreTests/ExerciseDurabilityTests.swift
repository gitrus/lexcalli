import Foundation
import GRDB
import LexcalliCore
import Testing

@testable import LexcalliStore

struct ExerciseDurabilityTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let directory: TemporaryDirectory
    let deck = Deck(
        name: "Greek", termLanguage: .init(identifier: "el"), meaningLanguage: .init(identifier: "en"),
        notes: [
            Note(term: "λέξη", meaning: "word", image: MediaReference(hash: "image", filename: "word.jpg")),
            Note(term: "δέντρο", meaning: "tree", audio: [MediaReference(hash: "audio", filename: "tree.m4a")]),
        ])

    init() throws { directory = try TemporaryDirectory() }
    var url: URL { directory.url.appending(path: "Lexcalli.sqlite") }

    @Test func realV1MigrationPreservesContentHistorySchedulingAndBackup() async throws {
        // Given a v1 library with one projected review
        let original = try DatabaseStore.open(at: url, migrator: .v1Fixture)
        try await original.save(deck, at: now)
        let session = UUID()
        let card = deck.notes[0].cards[0].id
        let event = CardReviewEvent(sessionID: session, cardID: card, rating: .good, answeredAt: now)
        try await original.writer.write { database in
            try database.execute(
                sql: "INSERT INTO practice_session (id, deck_id, opened_at, ended_at) VALUES (?, ?, ?, ?)",
                arguments: [session, deck.id, now.milliseconds, now.milliseconds])
            try CardReviewEventRecord(event).insert(database)
            let initial = try #require(try DatabaseStore.fetchProjection(card, database))
            let projected = try Projector().project(initial, observations: [SchedulingObservation(event)])
            try DatabaseStore.saveProjection(projected, database)
        }
        let projection = try await original.projection(of: card)
        try original.close()

        // When
        let upgraded = try DatabaseStore.open(at: url)

        // Then
        var content = upgraded.deck(deck.id).makeAsyncIterator()
        #expect(try await content.next() == deck)
        #expect(try await upgraded.reviewEvents(of: card) == [event])
        #expect(try await upgraded.projection(of: card) == projection)
        #expect(try await upgraded.session(session)?.mode == .flashcards)
        var summaries = upgraded.deckSummaries().makeAsyncIterator()
        #expect(try await summaries.next()?.first { $0.id == deck.id }?.hasCardReviews == true)

        // Then the review unlocks Mixed
        let mixed = try await upgraded.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        #expect(mixed.session.mode == .mixed)

        // Then the snapshot still has the v1 schema and history
        let backup = try DatabaseQueue(path: DatabaseStore.snapshotURL(for: url).path())
        #expect(try await backup.read { try $0.tableExists("exercise_event") } == false)
        #expect(
            try await backup.read { try $0.columns(in: "practice_session").contains { $0.name == "mode" } } == false)
        #expect(try await backup.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM card_review_event") } == 1)
        try backup.close()
        try upgraded.close()
    }

    @Test func failedRealMigrationLeavesV1AndBackupUntouched() async throws {
        let original = try DatabaseStore.open(at: url, migrator: .v1Fixture)
        try await original.save(deck, at: now)
        // A conflicting object makes the actual v2 migration fail after ALTER TABLE, inside the copy.
        try await original.writer.write { try $0.create(table: "exercise_event") { $0.column("collision") } }
        try original.close()
        #expect {
            try DatabaseStore.open(at: url)
        } throws: { error in
            guard case StoreOpenError.migrationFailed = error else { return false }
            return true
        }
        for file in [url, DatabaseStore.snapshotURL(for: url)] {
            let database = try DatabaseQueue(path: file.path())
            #expect(
                try await database.read { try $0.columns(in: "practice_session").contains { $0.name == "mode" } }
                    == false)
            #expect(
                try await database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM note") } == deck.notes.count)
            try database.close()
        }
    }

    @Test func gradeMigrationIndexesSchedulingLookup() async throws {
        // Given a v4 library
        let original = try DatabaseQueue(path: url.path(), configuration: DatabaseStore.configuration)
        try DatabaseMigrator.lexcalli.migrate(original, upTo: "v4-practice-mixes")
        try original.close()

        // When
        let upgraded = try DatabaseStore.open(at: url)

        // Then
        try await upgraded.writer.read { db in
            let plan = try Row.fetchAll(
                db,
                sql: """
                    EXPLAIN QUERY PLAN SELECT grade, answered_at, idempotency_key FROM exercise_event
                    WHERE note_id = ? AND direction = ? AND grade IS NOT NULL
                    """, arguments: [UUID(), 0])
            #expect(plan.contains { ($0["detail"] as String).contains("USING INDEX exercise_event_graded_card") })
        }
        try upgraded.close()
    }

    @Test func failedGradeMigrationLeavesV4AndSnapshotUntouched() async throws {
        // Given a v4 library whose upgrade to v5 will fail
        let session = UUID()
        let prompt = try #require(WritingExercise().prompt(for: deck.notes[0]))
        let payload = try ExerciseEventPayload(
            ExerciseEvent(sessionID: session, answeredAt: now, attempt: .writing(prompt: prompt, response: "λέξη"))
        ).encoded()
        let original = try DatabaseQueue(path: url.path(), configuration: DatabaseStore.configuration)
        try DatabaseMigrator.lexcalli.migrate(original, upTo: "v4-practice-mixes")
        try await original.write { database in
            try DatabaseStore.save(deck, at: now, database)
            try database.execute(
                sql: "INSERT INTO practice_session (id, opened_at, ended_at, mode) VALUES (?, ?, ?, 1)",
                arguments: [session, now.milliseconds, now.milliseconds])
            try database.execute(
                sql: """
                    INSERT INTO practice_session_deck (session_id, deck_id, position, exercises_unlocked)
                    VALUES (?, ?, 0, 1)
                    """, arguments: [session, deck.id])
            try database.execute(
                sql: """
                    INSERT INTO exercise_event
                    (idempotency_key, practice_session_id, note_id, direction, answered_at, payload)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    UUID(), session, prompt.cardID.noteID, prompt.cardID.direction.rawValue, now.milliseconds, payload,
                ])
            // The existing column makes the actual v5 migration fail, inside the copy.
            try database.execute(sql: "ALTER TABLE exercise_event ADD COLUMN grade TEXT")
        }
        let before = try await original.read(Self.contents)
        try original.close()

        // When / Then
        #expect {
            try DatabaseStore.open(at: url)
        } throws: { error in
            guard case StoreOpenError.migrationFailed(let snapshot, _) = error else { return false }
            return snapshot == DatabaseStore.snapshotURL(for: url)
        }

        // Then every row is unchanged in the library and the snapshot
        #expect(before["exercise_event"]?.count == 1)
        #expect(before["grdb_migrations"]?.count == 4)
        for file in [url, DatabaseStore.snapshotURL(for: url)] {
            let database = try DatabaseQueue(path: file.path())
            #expect(try await database.read(Self.contents) == before)
            try database.close()
        }
    }

    @Test func unreadablePayloadDoesNotBlockScheduling() async throws {
        // Given a saved Writing answer whose payload became unreadable
        let store = try DatabaseStore.open(at: url)
        try await store.save(deck, at: now)
        let first = try await store.openSession(UUID(), deck: deck.id, at: now)
        _ = try await store.record(
            CardReviewEvent(sessionID: first.session.id, cardID: first.queue[0], rating: .good, answeredAt: now))
        let mixed = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let prompt = try #require(WritingExercise().prompt(for: deck.notes[0]))
        let event = ExerciseEvent(
            sessionID: mixed.session.id, answeredAt: now, attempt: .writing(prompt: prompt, response: "λέξη"))
        _ = try await store.record(event)
        try await store.writer.write { try $0.execute(sql: "UPDATE exercise_event SET payload = x'00'") }
        try store.close()

        // When
        let reopened = try DatabaseStore.open(at: url)
        let recovery = try await reopened.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)

        // Then the answer is still scheduled once
        #expect(recovery.recovered.projectedCards == [prompt.cardID])
        #expect(!recovery.recovered.needsRepair)
        let projected = try #require(try await reopened.projection(of: prompt.cardID))
        #expect(projected.checkpoint?.eventCount == 1)
        #expect(try await reopened.recalculate(prompt.cardID) == projected)

        // Then
        await #expect(throws: StoreError.corruptRow("exercise_event")) {
            _ = try await reopened.exerciseEvents(in: mixed.session.id)
        }
        try reopened.close()
    }

    @Test func exerciseSnapshotsAndGradesSurviveRecovery() async throws {
        // Given a Mixed session left open with a Writing and a Pick-one answer
        let store = try DatabaseStore.open(at: url)
        try await store.save(deck, at: now)
        let first = try await store.openSession(UUID(), deck: deck.id, at: now)
        _ = try await store.record(
            CardReviewEvent(
                sessionID: first.session.id, cardID: first.queue[0], rating: .good, answeredAt: now))
        let mixed = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        var before: [Card.ID: CardProjection] = [:]
        var history: [Card.ID: [CardReviewEvent]] = [:]
        for card in deck.notes.flatMap(\.cards) {
            before[card.id] = try await store.projection(of: card.id)
            history[card.id] = try await store.reviewEvents(of: card.id)
        }
        let prompt = try #require(WritingExercise().prompt(for: deck.notes[0]))
        let event = ExerciseEvent(
            sessionID: mixed.session.id, answeredAt: now.addingTimeInterval(1),
            attempt: .writing(prompt: prompt, response: "  λεξη "))
        _ = try await store.record(event)
        let choice = PickOnePrompt(
            cardID: deck.notes[1].cards[0].id, question: deck.notes[1].term, expectedAnswer: deck.notes[1].meaning,
            options: deck.notes.map { PickOneOption(noteID: $0.id, answer: $0.meaning) })
        let choiceEvent = ExerciseEvent(
            sessionID: mixed.session.id, answeredAt: now.addingTimeInterval(2),
            attempt: .pickOne(prompt: choice, selected: deck.notes[0].id))
        _ = try await store.record(choiceEvent)

        // Given the note was edited afterwards
        var changed = deck
        changed.notes[0].term = "edited after confirmation"
        try await store.save(changed, at: now)
        try store.close()

        // When
        let reopened = try DatabaseStore.open(at: url)

        // Then
        #expect(try await reopened.exerciseEvents(in: mixed.session.id) == [event, choiceEvent])
        var summaries = reopened.deckSummaries().makeAsyncIterator()
        #expect(try await summaries.next()?.first { $0.id == deck.id }?.hasCardReviews == true)

        // When
        let recovery = try await reopened.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)

        // Then
        #expect(recovery.recovered.endedSessions == [mixed.session.id])
        let assessed = [event.attempt.cardID, choiceEvent.attempt.cardID]
        #expect(Set(recovery.recovered.projectedCards) == Set(assessed))
        #expect(!recovery.recovered.needsRepair)

        // Then saving or ending again adds nothing
        #expect(try await reopened.record(event) == .alreadyRecorded)
        #expect(try await reopened.endSession(mixed.session.id, at: now).projectedCards.isEmpty)

        // Then
        for card in deck.notes.flatMap(\.cards) {
            let projected = try #require(try await reopened.projection(of: card.id))
            if assessed.contains(card.id) {
                let initial = try #require(before[card.id])
                #expect(projected.scheduling.reps == initial.scheduling.reps + 1)
                #expect(try await reopened.recalculate(card.id) == projected)
            } else {
                #expect(projected == before[card.id])
            }
            #expect(try await reopened.reviewEvents(of: card.id) == history[card.id])
        }
        try reopened.close()
    }

    /// Every row of every table, to show that a file kept its data.
    private static func contents(_ database: Database) throws -> [String: [[DatabaseValue]]] {
        let tables = try String.fetchAll(database, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        return try Dictionary(
            uniqueKeysWithValues: tables.map { table in
                let rows = try Row.fetchAll(database, sql: "SELECT * FROM \(table) ORDER BY rowid")
                return (table, rows.map { Array($0.databaseValues) })
            })
    }
}

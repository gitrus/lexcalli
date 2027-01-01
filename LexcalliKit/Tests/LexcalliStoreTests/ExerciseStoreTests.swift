import Foundation
import Testing

@testable import LexcalliCore
@testable import LexcalliStore

struct ExerciseStoreTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let deck = Deck(
        name: "Greek", termLanguage: .init(identifier: "el"), meaningLanguage: .init(identifier: "en"),
        notes: [Note(term: "λέξη", meaning: "word"), Note(term: "δέντρο", meaning: "tree")])

    func unlock(_ store: any TestableStore) async throws {
        try await store.save(deck, at: now)
        let session = try await store.openSession(UUID(), deck: deck.id, at: now)
        _ = try await store.record(
            CardReviewEvent(
                sessionID: session.session.id, cardID: session.queue[0], rating: .good, answeredAt: now))
    }

    func writing(_ session: PracticeSession, note: Note, key: UUID = UUID(), response: String = " λεξη ") throws
        -> ExerciseEvent
    {
        let prompt = try #require(WritingExercise().prompt(for: note))
        return ExerciseEvent(
            idempotencyKey: key, sessionID: session.id, answeredAt: now,
            attempt: .writing(prompt: prompt, response: response))
    }

    @Test(arguments: StoreKind.allCases)
    func unlocksFromSavedReviewBeforeProjection(_ kind: StoreKind) async throws {
        let store = try kind.make()
        try await store.save(deck, at: now)
        var summaries = store.deckSummaries().makeAsyncIterator()
        #expect(try await summaries.next()?.map(\.hasCardReviews) == [false])
        await #expect(throws: ReviewStoreError.mixedLocked(deck.id)) {
            _ = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        }
        let session = try await store.openSession(UUID(), deck: deck.id, at: now)
        let before = try await store.projection(of: session.queue[0])
        _ = try await store.record(
            CardReviewEvent(
                sessionID: session.session.id, cardID: session.queue[0], rating: .good, answeredAt: now))
        // The summary flips on the saved event itself, before any projection.
        #expect(try await summaries.next()?.map(\.hasCardReviews) == [true])
        #expect(try await store.projection(of: session.queue[0]) == before)
    }

    @Test(arguments: StoreKind.allCases)
    func exerciseRetrySchedulesOnlyTheAssessedDirectionOnce(_ kind: StoreKind) async throws {
        // Given a due forward card
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let forward = try #require(opened.queue.first { $0.direction == .forward })
        let note = try #require(deck.notes.first { $0.id == forward.noteID })
        let event = try writing(opened.session, note: note)
        let reverse = event.attempt.cardID
        let forwardBefore = try await store.projection(of: forward)
        let reverseBefore = try #require(try await store.projection(of: reverse))

        // When
        let saved = try await store.record(event)
        let retried = try await store.record(event)

        // Then it is recorded once, leaves the round, and schedules nothing yet
        #expect(saved == .recorded)
        #expect(retried == .alreadyRecorded)
        let reopened = try await store.openSession(opened.session.id, deck: deck.id, mode: .mixed, at: now)
        #expect(!reopened.queue.contains { $0.noteID == note.id })
        #expect(try await store.projection(of: reverse) == reverseBefore)

        // When
        let report = try await store.endSession(opened.session.id, at: now)

        // Then only the reverse card gets one review, without a card log entry
        #expect(report.projectedCards == [reverse])
        let projected = try #require(try await store.projection(of: reverse))
        #expect(projected.scheduling.reps == reverseBefore.scheduling.reps + 1)
        #expect(try await store.projection(of: forward) == forwardBefore)
        #expect(try await store.reviewEvents(of: reverse).isEmpty)
        #expect(try await store.exerciseEvents(in: opened.session.id) == [event])

        // When
        let lateRetry = try await store.record(event)
        let secondEnd = try await store.endSession(opened.session.id, at: now)
        let recalculated = try await store.recalculate(reverse)

        // Then
        #expect(lateRetry == .alreadyRecorded)
        #expect(secondEnd.projectedCards.isEmpty)
        #expect(recalculated == projected)

        // When the same key arrives with another grade, then it is a conflict
        let conflict = ExerciseEvent(
            idempotencyKey: event.id, sessionID: event.sessionID, answeredAt: event.answeredAt,
            attempt: event.attempt, grade: event.grade == .good ? .hard : .good)
        await #expect(throws: ReviewStoreError.idempotencyConflict(event.id)) { _ = try await store.record(conflict) }

        // Then the forward card is still due in the next round
        let next = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        #expect(next.queue.contains(forward))
    }

    @Test(arguments: StoreKind.allCases)
    func lateExerciseTriggersRepairAcrossBothLogs(_ kind: StoreKind) async throws {
        // Given a projected card review
        let store = try kind.make()
        try await unlock(store)
        let note = deck.notes[0]
        let card = Card.ID(noteID: note.id, direction: .reverse)
        let flash = try await store.openSession(UUID(), deck: deck.id, at: now)
        let review = CardReviewEvent(
            idempotencyKey: UUID(uuidString: "F0000000-0000-0000-0000-000000000001")!,
            sessionID: flash.session.id, cardID: card, rating: .easy, answeredAt: now)
        _ = try await store.record(review)
        _ = try await store.endSession(flash.session.id, at: now)
        let checkpoint = try #require(try await store.projection(of: card))

        // When an exercise from the same millisecond sorts before it
        let mixed = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let early = try writing(
            mixed.session, note: note, key: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!)
        _ = try await store.record(early)
        let report = try await store.endSession(mixed.session.id, at: now)

        // Then the card needs repair and keeps its state, also in the next session
        #expect(report.needsRecalculation == [card])
        #expect(try await store.projection(of: card) == checkpoint)
        let next = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        #expect(next.recovered.needsRecalculation == [card])

        // When
        let rebuilt = try await store.recalculate(card)

        // Then both logs count, in order, and the repair is cleared
        let observations = [SchedulingObservation(review), try #require(early.schedulingObservation)]
        let expected = try Projector().rebuild(cardID: card, baseline: checkpoint.baseline, observations: observations)
        #expect(rebuilt == expected)
        #expect(rebuilt.checkpoint?.position == review.position)
        #expect(rebuilt.checkpoint?.eventCount == 2)
        #expect(try await store.reviewEvents(of: card) == [review])
        #expect(try await store.openSession(next.session.id, deck: deck.id, mode: .mixed, at: now).recovered == .init())
    }

    @Test(arguments: StoreKind.allCases)
    func lateCardReviewAfterExerciseNeedsRepair(_ kind: StoreKind) async throws {
        // Given a projected exercise
        let store = try kind.make()
        try await unlock(store)
        let card = Card.ID(noteID: deck.notes[0].id, direction: .reverse)
        let mixed = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let exercise = try writing(mixed.session, note: deck.notes[0])
        _ = try await store.record(exercise)
        #expect(try await store.endSession(mixed.session.id, at: now).projectedCards == [card])
        let checkpoint = try #require(try await store.projection(of: card))

        // When a card review answered earlier is saved
        let flash = try await store.openSession(UUID(), deck: deck.id, at: now)
        let late = CardReviewEvent(
            sessionID: flash.session.id, cardID: card, rating: .again, answeredAt: now.addingTimeInterval(-60))
        _ = try await store.record(late)
        let report = try await store.endSession(flash.session.id, at: now)

        // Then the card needs repair and keeps its state
        #expect(report.needsRecalculation == [card])
        #expect(try await store.projection(of: card) == checkpoint)

        // When
        let rebuilt = try await store.recalculate(card)

        // Then both logs count, in order, and the repair is cleared
        let observations = [SchedulingObservation(late), try #require(exercise.schedulingObservation)]
        let expected = try Projector().rebuild(cardID: card, baseline: checkpoint.baseline, observations: observations)
        #expect(rebuilt == expected)
        #expect(expected.checkpoint?.eventCount == 2)
        #expect(try await store.openSession(UUID(), deck: deck.id, at: now).recovered == .init())
    }

    @Test(arguments: StoreKind.allCases)
    func interleavedLogsMatchRebuildAtEveryCheckpoint(_ kind: StoreKind) async throws {
        enum Answer {
            case flashcard(Rating)
            case writing(String)
        }

        // Given answers to one card that alternate between the two logs
        let store = try kind.make()
        try await unlock(store)
        let note = deck.notes[0]
        let card = Card.ID(noteID: note.id, direction: .reverse)
        let baseline = try #require(try await store.projection(of: card)).baseline
        let prompt = try #require(WritingExercise().prompt(for: note))
        // Days two and four each have two answers in the same millisecond, with either log first.
        let answers: [(day: Double, answer: Answer)] = [
            (1, .flashcard(.good)), (2, .writing("λεξη")), (2, .flashcard(.easy)), (4, .flashcard(.hard)),
            (4, .writing("λέξη")), (9, .writing("δέντρο")), (10, .flashcard(.good)),
        ]
        var observations: [SchedulingObservation] = []
        for (index, step) in answers.enumerated() {
            // When
            let date = now.addingTimeInterval(step.day * 86_400)
            let key = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000000\(index)"))
            let session = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: date).session
            switch step.answer {
            case .flashcard(let rating):
                let event = CardReviewEvent(
                    idempotencyKey: key, sessionID: session.id, cardID: card, rating: rating, answeredAt: date)
                _ = try await store.record(event)
                observations.append(SchedulingObservation(event))
            case .writing(let response):
                let event = ExerciseEvent(
                    idempotencyKey: key, sessionID: session.id, answeredAt: date,
                    attempt: .writing(prompt: prompt, response: response))
                _ = try await store.record(event)
                observations.append(try #require(event.schedulingObservation))
            }
            let report = try await store.endSession(session.id, at: date)

            // Then
            #expect(report.projectedCards == [card])
            let rebuilt = try Projector().rebuild(
                cardID: card, baseline: baseline, observations: observations.reversed())
            #expect(try await store.projection(of: card) == rebuilt, "after answer \(index)")
            #expect(rebuilt.checkpoint?.eventCount == index + 1)
        }
    }

    @Test(arguments: StoreKind.allCases)
    func rejectsIncompatibleModeAndInvalidAttempt(_ kind: StoreKind) async throws {
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        await #expect(throws: ReviewStoreError.incompatibleSession(opened.session.id)) {
            _ = try await store.openSession(opened.session.id, deck: deck.id, at: now)
        }
        let otherDeck = Deck(
            name: "Other", termLanguage: .init(identifier: "en"), meaningLanguage: .init(identifier: "el"))
        try await store.save(otherDeck, at: now)
        await #expect(throws: ReviewStoreError.incompatibleSession(opened.session.id)) {
            _ = try await store.openSession(opened.session.id, deck: otherDeck.id, mode: .mixed, at: now)
        }
        let invalid = try writing(opened.session, note: deck.notes[0], response: " \n")
        await #expect(throws: ReviewStoreError.invalidExercise(invalid.id)) { _ = try await store.record(invalid) }
        let foreign = try writing(opened.session, note: Note(term: "foreign", meaning: "outside"))
        await #expect(throws: ReviewStoreError.cardNotInSessionDeck(foreign.attempt.cardID)) {
            _ = try await store.record(foreign)
        }
        _ = try await store.endSession(opened.session.id, at: now)
        let fresh = try writing(opened.session, note: deck.notes[0])
        await #expect(throws: ReviewStoreError.sessionNotOpen(opened.session.id)) { _ = try await store.record(fresh) }
    }

    @Test(arguments: StoreKind.allCases)
    func canonicallyEquivalentButDifferentPayloadConflicts(_ kind: StoreKind) async throws {
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let first = try writing(opened.session, note: deck.notes[0], response: "ά")
        let different = try writing(opened.session, note: deck.notes[0], key: first.id, response: "α\u{301}")
        _ = try await store.record(first)
        await #expect(throws: ReviewStoreError.idempotencyConflict(first.id)) {
            _ = try await store.record(different)
        }
        let history = try await store.exerciseEvents(in: opened.session.id)
        #expect(history.count == 1)
        #expect(try ExerciseEventPayload(history[0]).encoded() == ExerciseEventPayload(first).encoded())
    }

    @Test(arguments: StoreKind.allCases)
    func choiceSnapshotsAreImmutableAndInvalidOptionsAreAtomic(_ kind: StoreKind) async throws {
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let card = Card.ID(noteID: deck.notes[0].id, direction: .forward)
        let prompt = PickOnePrompt(
            cardID: card, question: deck.notes[0].term, expectedAnswer: deck.notes[0].meaning,
            options: deck.notes.map { PickOneOption(noteID: $0.id, answer: $0.meaning) })
        let event = ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now,
            attempt: .pickOne(prompt: prompt, selected: deck.notes[1].id))
        #expect(try await store.record(event) == .recorded)
        var edited = deck
        edited.notes[0].meaning = "edited"
        try await store.save(edited, at: now)
        #expect(try await store.exerciseEvents(in: opened.session.id) == [event])
        let duplicate = PickOnePrompt(
            cardID: card, question: "prompt", expectedAnswer: "same",
            options: deck.notes.map { PickOneOption(noteID: $0.id, answer: "same") })
        let invalid = ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now,
            attempt: .pickOne(prompt: duplicate, selected: deck.notes[0].id))
        await #expect(throws: ReviewStoreError.invalidExercise(invalid.id)) { _ = try await store.record(invalid) }
        #expect(try await store.exerciseEvents(in: opened.session.id) == [event])
    }

    @Test(arguments: StoreKind.allCases)
    func matchPairsSavesPairingWithoutSchedulingAndRejectsForeignCompanions(_ kind: StoreKind) async throws {
        // Given a wrong pairing of two notes
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let card = Card.ID(noteID: deck.notes[0].id, direction: .forward)
        let left = deck.notes.map { MatchPairsItem(noteID: $0.id, text: $0.term) }
        let right = deck.notes.reversed().map { MatchPairsItem(noteID: $0.id, text: $0.meaning) }
        let prompt = MatchPairsPrompt(cardID: card, left: left, right: right)
        let before = try await store.projection(of: card)
        let reviewsBefore = try await store.reviewEvents(of: card)
        let crossed = [deck.notes[0].id: deck.notes[1].id, deck.notes[1].id: deck.notes[0].id]
        let event = ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now, attempt: .matchPairs(prompt: prompt, pairing: crossed))

        // When
        let saved = try await store.record(event)
        let retried = try await store.record(event)

        // Then the pairing is recorded once, without a grade or a card review
        #expect(saved == .recorded)
        #expect(retried == .alreadyRecorded)
        #expect(event.grade == nil)
        #expect(try await store.exerciseEvents(in: opened.session.id) == [event])
        #expect(try await store.projection(of: card) == before)
        #expect(try await store.reviewEvents(of: card) == reviewsBefore)

        // When a companion comes from outside the deck, then the answer is rejected
        let foreign = Note(term: "foreign", meaning: "outside")
        let withForeign = MatchPairsPrompt(
            cardID: card, left: [left[0], MatchPairsItem(noteID: foreign.id, text: foreign.term)],
            right: [right[1], MatchPairsItem(noteID: foreign.id, text: foreign.meaning)])
        let invalid = ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now,
            attempt: .matchPairs(prompt: withForeign, pairing: [card.noteID: card.noteID, foreign.id: foreign.id]))
        await #expect(throws: ReviewStoreError.invalidExercise(invalid.id)) { _ = try await store.record(invalid) }
        #expect(try await store.exerciseEvents(in: opened.session.id) == [event])

        // When
        let report = try await store.endSession(opened.session.id, at: now)

        // Then
        #expect(report.projectedCards.isEmpty)
        #expect(try await store.projection(of: card) == before)
    }

    @Test(arguments: StoreKind.allCases)
    func mixedCardReviewsProjectOnceAndKeysCannotCrossLogs(_ kind: StoreKind) async throws {
        // Given a flashcard review in a Mixed session
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let card = try #require(opened.queue.first)
        let review = CardReviewEvent(sessionID: opened.session.id, cardID: card, rating: .good, answeredAt: now)
        let before = try #require(try await store.projection(of: card))

        // When
        let saved = try await store.record(review)
        let retried = try await store.record(review)

        // Then
        #expect(saved == .recorded)
        #expect(retried == .alreadyRecorded)

        // When an exercise reuses the review's key, then it is a conflict
        let exercise = try writing(opened.session, note: deck.notes[0], key: review.id)
        await #expect(throws: ReviewStoreError.idempotencyConflict(review.id)) { _ = try await store.record(exercise) }

        // When a review reuses an exercise's key, then it is a conflict
        let otherNote = try #require(deck.notes.first { $0.id != card.noteID })
        let savedExercise = try writing(opened.session, note: otherNote)
        _ = try await store.record(savedExercise)
        let collision = CardReviewEvent(
            idempotencyKey: savedExercise.id, sessionID: opened.session.id, cardID: card, rating: .easy, answeredAt: now
        )
        await #expect(throws: ReviewStoreError.idempotencyConflict(savedExercise.id)) {
            _ = try await store.record(collision)
        }

        // When
        _ = try await store.endSession(opened.session.id, at: now)
        let projected = try #require(try await store.projection(of: card))
        _ = try await store.endSession(opened.session.id, at: now)

        // Then
        #expect(projected.scheduling.reps == before.scheduling.reps + 1)
        #expect(try await store.projection(of: card) == projected)
        #expect(try await store.record(review) == .alreadyRecorded)
    }
}

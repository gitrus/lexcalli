import Foundation
import Testing

@testable import LexcalliCore
@testable import LexcalliStore

extension ExerciseStoreTests {
    @Test(arguments: StoreKind.allCases)
    func writingSkipsReverseCardAwaitingRepair(_ kind: StoreKind) async throws {
        // Given a due forward card whose reverse card awaits repair
        let store = try kind.make()
        try await store.save(deck, at: now)
        let note = deck.notes[0]
        let forward = Card.ID(noteID: note.id, direction: .forward)
        let reverse = Card.ID(noteID: note.id, direction: .reverse)
        let writing = try #require(WritingExercise().prompt(for: note))
        try await leaveAwaitingRepair(reverse, in: store)

        // When
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)

        // Then the forward card falls back to a flashcard
        #expect(opened.recovered.needsRecalculation == [reverse])
        #expect(try writingOnlyPrompt(for: forward, in: opened) == .flashcard(forward))

        // When
        _ = try await store.recalculate(reverse)
        let reopened = try await store.openSession(opened.session.id, deck: deck.id, mode: .mixed, at: now)

        // Then
        #expect(try writingOnlyPrompt(for: forward, in: reopened) == .writing(writing))
    }

    /// Projects one review, then ends a session holding an earlier one. The saved reviews also unlock Mixed.
    private func leaveAwaitingRepair(_ card: Card.ID, in store: any TestableStore) async throws {
        for answeredAt in [now, now.addingTimeInterval(-60)] {
            let session = try await store.openSession(UUID(), deck: deck.id, at: now).session
            _ = try await store.record(
                CardReviewEvent(sessionID: session.id, cardID: card, rating: .good, answeredAt: answeredAt))
            _ = try await store.endSession(session.id, at: now)
        }
    }

    /// The prompt a queued card gets when Writing is the only exercise besides the flashcard fallback.
    private func writingOnlyPrompt(for card: Card.ID, in opened: OpenedSession) throws -> ExercisePrompt {
        let engines = ExerciseEnginesByMode([.mixed: [WritingExercise()]])
        var random = SystemRandomNumberGenerator()
        let run = try PracticeRun(opened: opened, decks: [deck.id: deck], engines: engines, using: &random)
        return try #require(run.items.first { $0.card == card }).prompt
    }

    @Test(arguments: StoreKind.allCases)
    func lostAcknowledgementAndFinishBeforeContinueRecordOnce(_ kind: StoreKind) async throws {
        let store = try kind.make()
        try await unlock(store)
        let opened = try await store.openSession(UUID(), deck: deck.id, mode: .mixed, at: now)
        let card = try #require(opened.queue.first)
        let note = try #require(deck.notes.first { $0.id == card.noteID })
        let prompt = try #require(WritingExercise().prompt(for: note))
        var run = try PracticeRun(session: opened.session, items: [PracticeItem(card: card, prompt: .writing(prompt))])
        let submitted = run.answerExercise(.writing("answer"), at: now)
        let first = try #require(submitted)
        // The write committed but its acknowledgement was lost.
        _ = try await store.record(first)
        let retried = run.answerExercise(.writing("changed input is ignored"), at: now.addingTimeInterval(10))
        let retry = try #require(retried)
        #expect(try ExerciseEventPayload(retry).encoded() == ExerciseEventPayload(first).encoded())
        #expect(try await store.record(retry) == .alreadyRecorded)
        run.acknowledge(retry.id)
        #expect(run.feedback != nil && !run.isComplete && run.answeredCount == 1)
        // Finish includes the acknowledged attempt without requiring Continue.
        _ = try await store.endSession(opened.session.id, at: now)
        #expect(try await store.exerciseEvents(in: opened.session.id) == [first])
        #expect(try await store.session(opened.session.id)?.status == .ended)
    }
}

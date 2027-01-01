import Foundation

public struct PracticeItem: Hashable, Sendable {
    public let card: Card.ID
    public let prompt: ExercisePrompt

    public init(card: Card.ID, prompt: ExercisePrompt) {
        self.card = card
        self.prompt = prompt
    }
}

public enum PracticeRunError: Error {
    case invalidPrompt
}

/// Progress through frozen items. Saved exercise feedback stays until explicitly continued.
public struct PracticeRun: Hashable, Sendable {
    /// Starts open. Once ended, the run takes no new answers.
    public private(set) var session: PracticeSession
    public let items: [PracticeItem]
    public private(set) var pending: PendingAttempt?
    public private(set) var feedback: ExerciseFeedback?
    public private(set) var flashcardsReviewed = 0
    public private(set) var exercisesCompleted = 0
    /// Zero-based presentation position, independent of saved attempts while feedback is visible.
    public private(set) var position = 0

    /// Existing Flashcards callers need no prompt generation.
    public init(session: PracticeSession, queue: [Card.ID]) {
        self.session = session
        self.items = queue.map { PracticeItem(card: $0, prompt: .flashcard($0)) }
    }

    /// Freeze one prompt per queued card using only its own deck's content.
    public init<R: RandomNumberGenerator>(
        opened: OpenedSession, decks: [Deck.ID: Deck], engines: ExerciseEnginesByMode, using random: inout R
    ) throws {
        let awaitingRepair = Set(opened.recovered.needsRecalculation + opened.recovered.failedCards)
        let items = try opened.items.map { item in
            guard let deck = decks[item.deckID], deck.notes.contains(where: { $0.id == item.cardID.noteID })
            else { throw ReviewStoreError.unknownCard(item.cardID) }
            let mode: PracticeMode = item.exercisesUnlocked ? opened.session.mode : .flashcards
            let prompt = engines.engine(for: mode).generate(card: item.cardID, notes: deck.notes, using: &random) {
                // Writing can assess the reverse card even when only the forward card is queued.
                $0.kind != .writing || !awaitingRepair.contains($0.cardID)
            }
            return PracticeItem(card: item.cardID, prompt: prompt)
        }
        try self.init(session: opened.session, items: items)
    }

    public init(session: PracticeSession, items: [PracticeItem]) throws {
        guard items.allSatisfy({ $0.card.noteID == $0.prompt.cardID.noteID }),
            session.mode == .mixed || items.allSatisfy({ $0.prompt.kind == .flashcard })
        else { throw PracticeRunError.invalidPrompt }
        self.session = session
        self.items = items
    }

    public var queue: [Card.ID] { items.map(\.card) }
    public var answeredCount: Int { flashcardsReviewed + exercisesCompleted }
    public var current: Card.ID? { position < items.count ? items[position].card : nil }
    public var currentPrompt: ExercisePrompt? { position < items.count ? items[position].prompt : nil }
    public var isComplete: Bool { current == nil }
    /// The session ended before the pending answer was saved, so resending it can't succeed.
    public var hasLostAnswer: Bool { session.status == .ended && pending != nil }

    /// The store ended the session: on finish, or because another one opened. Later calls keep the first date.
    public mutating func end(at date: Date) {
        guard session.status == .open else { return }
        session.endedAt = Date(milliseconds: date.milliseconds)
    }

    /// Duplicate taps or retries retain the first immutable event.
    public mutating func answer(_ rating: Rating, at date: Date, idempotencyKey: UUID = UUID()) -> CardReviewEvent? {
        if let pending {
            guard case .card(let event) = pending else { return nil }
            return event
        }
        guard session.status == .open, feedback == nil, case .flashcard(let card) = currentPrompt else { return nil }
        let event = CardReviewEvent(
            idempotencyKey: idempotencyKey, sessionID: session.id, cardID: card, rating: rating, answeredAt: date)
        pending = .card(event)
        return event
    }

    public mutating func answerExercise(
        _ response: ExerciseResponse, at date: Date, idempotencyKey: UUID = UUID()
    ) -> ExerciseEvent? {
        if let pending {
            guard case .exercise(let event) = pending else { return nil }
            return event
        }
        guard session.status == .open, feedback == nil, session.mode == .mixed, let prompt = currentPrompt,
            let attempt = ExerciseAttempt(prompt: prompt, response: response)
        else { return nil }
        let event = ExerciseEvent(
            idempotencyKey: idempotencyKey, sessionID: session.id, answeredAt: date, attempt: attempt)
        pending = .exercise(event)
        return event
    }

    /// Card reviews advance immediately. New exercises acknowledge durability without hiding feedback.
    @discardableResult
    public mutating func acknowledge(_ idempotencyKey: UUID) -> Bool {
        guard let pending, pending.id == idempotencyKey else { return false }
        self.pending = nil
        switch pending {
        case .card:
            flashcardsReviewed += 1
            position += 1
        case .exercise(let event):
            exercisesCompleted += 1
            feedback = event.attempt.feedback
        }
        return true
    }

    @discardableResult
    public mutating func continueAfterFeedback() -> Bool {
        guard feedback != nil, pending == nil else { return false }
        feedback = nil
        position += 1
        return true
    }
}

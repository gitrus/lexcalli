import Foundation

/// A deck as the list shows it, without its notes.
public struct DeckSummary: Identifiable, Hashable, Sendable {
    public let id: Deck.ID
    public var name: String
    public var termLanguage: Locale.Language
    public var meaningLanguage: Locale.Language
    public var noteCount: Int
    public var cardCount: Int
    /// Cards no longer new, from ended sessions or an imported history.
    public var studiedCardCount: Int
    /// A card review is saved, whether or not it's projected yet; unlocks Mixed.
    public var hasCardReviews: Bool
    /// Hidden from the deck list and practice; its notes, cards and history are kept.
    public var isArchived: Bool

    public init(
        id: Deck.ID, name: String, termLanguage: Locale.Language, meaningLanguage: Locale.Language, noteCount: Int,
        cardCount: Int, studiedCardCount: Int, hasCardReviews: Bool = false, isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.termLanguage = termLanguage
        self.meaningLanguage = meaningLanguage
        self.noteCount = noteCount
        self.cardCount = cardCount
        self.studiedCardCount = studiedCardCount
        self.hasCardReviews = hasCardReviews
        self.isArchived = isArchived
    }

    public init(_ deck: Deck, studiedCardCount: Int = 0, hasCardReviews: Bool = false, isArchived: Bool = false) {
        self.init(
            id: deck.id,
            name: deck.name,
            termLanguage: deck.termLanguage,
            meaningLanguage: deck.meaningLanguage,
            noteCount: deck.notes.count,
            cardCount: deck.notes.reduce(0) { $0 + $1.cards.count },
            studiedCardCount: studiedCardCount,
            hasCardReviews: hasCardReviews,
            isArchived: isArchived
        )
    }
}

/// Observing methods yield the current value, then each change; cancelling the consumer stops observation.
public protocol DeckStore: Sendable {
    func deckSummaries() -> AsyncThrowingStream<[DeckSummary], any Error>

    /// Yields `nil` while the deck doesn't exist.
    func deck(_ id: Deck.ID) -> AsyncThrowingStream<Deck?, any Error>

    /// Upserts the deck and its notes. New notes get cards due from `date`; existing cards keep their history.
    /// A new deck starts unarchived; an existing one keeps its archive state.
    func save(_ deck: Deck, at date: Date) async throws

    /// Saves a deck the learner imported, as `save` does, and brings it back from the archive, in one write.
    func saveImported(_ deck: Deck, at date: Date) async throws

    /// Hides the deck from lists and practice, or shows it again, keeping everything in it.
    /// Throws `ReviewStoreError.unknownDeck` when the deck doesn't exist.
    func setArchived(_ isArchived: Bool, deck: Deck.ID) async throws
}

/// A queued card and its source deck, without a prompt or learner input.
public struct SessionQueueItem: Hashable, Sendable {
    public let cardID: Card.ID
    public let deckID: Deck.ID
    public let exercisesUnlocked: Bool

    public init(cardID: Card.ID, deckID: Deck.ID, exercisesUnlocked: Bool) {
        self.cardID = cardID
        self.deckID = deckID
        self.exercisesUnlocked = exercisesUnlocked
    }
}

public struct OpenedSession: Hashable, Sendable {
    public let session: PracticeSession
    public let items: [SessionQueueItem]
    public var queue: [Card.ID] { items.map(\.cardID) }
    /// Recovery of unfinished sessions and ended history still awaiting recalculation.
    public let recovered: ProjectionReport

    public init(session: PracticeSession, items: [SessionQueueItem], recovered: ProjectionReport) {
        self.session = session
        self.items = items
        self.recovered = recovered
    }

    public init(session: PracticeSession, deck: Deck.ID, queue: [Card.ID], recovered: ProjectionReport) {
        self.init(
            session: session,
            items: queue.map {
                SessionQueueItem(cardID: $0, deckID: deck, exercisesUnlocked: session.mode == .mixed)
            }, recovered: recovered)
    }
}

public struct ProjectionReport: Hashable, Sendable {
    public var endedSessions: [PracticeSession.ID] = []
    public var projectedCards: [Card.ID] = []
    /// Ended history is ahead of the checkpoint or changed before it; state is kept until recalculated.
    public var needsRecalculation: [Card.ID] = []
    /// The projector failed unexpectedly, e.g. FSRS rejected an event; state is kept.
    public var failedCards: [Card.ID] = []

    public var needsRepair: Bool { !needsRecalculation.isEmpty || !failedCards.isEmpty }

    public init(
        endedSessions: [PracticeSession.ID] = [],
        projectedCards: [Card.ID] = [],
        needsRecalculation: [Card.ID] = [],
        failedCards: [Card.ID] = []
    ) {
        self.endedSessions = endedSessions
        self.projectedCards = projectedCards
        self.needsRecalculation = needsRecalculation
        self.failedCards = failedCards
    }

    public mutating func merge(_ other: ProjectionReport) {
        endedSessions += other.endedSessions
        projectedCards += other.projectedCards
        needsRecalculation += other.needsRecalculation
        failedCards += other.failedCards
    }
}

public enum RecordOutcome: Hashable, Sendable {
    case recorded
    /// Same key and content already saved: the retry is acknowledged.
    case alreadyRecorded
}

/// One immutable write command, whichever log owns its event.
public enum PendingAttempt: Hashable, Sendable {
    case card(CardReviewEvent)
    case exercise(ExerciseEvent)

    public var id: UUID {
        switch self {
        case .card(let event): event.id
        case .exercise(let event): event.id
        }
    }
}

public enum ReviewStoreError: Error, Hashable, Sendable {
    case unknownDeck(Deck.ID)
    case unknownSession(PracticeSession.ID)
    case sessionNotOpen(PracticeSession.ID)
    /// Imported history arrives through import, not `record`.
    case eventWithoutSession(UUID)
    case unknownCard(Card.ID)
    case cardNotInSessionDeck(Card.ID)
    case idempotencyConflict(UUID)
    case incompatibleSession(PracticeSession.ID)
    case mixedLocked(Deck.ID)
    case invalidExercise(UUID)
    case mixItemAlreadyAnswered(Card.ID)
}

/// Recording only appends; ending a session, or opening the next one, projects events into scheduling.
public protocol ReviewStore: Sendable {
    /// Ends and projects open sessions, then opens this one in one write. Reports pending repairs,
    /// including on retry, and excludes those cards from the queue until recalculated.
    func openSession(
        _ id: PracticeSession.ID, deck: Deck.ID, mode: PracticeMode, at date: Date
    ) async throws -> OpenedSession

    func record(_ event: ExerciseEvent) async throws -> RecordOutcome
    /// Durable history/verification read; currently exercised by shared store and relaunch tests.
    func exerciseEvents(in session: PracticeSession.ID) async throws -> [ExerciseEvent]

    /// Returns `.alreadyRecorded` for a retried event.
    func record(_ event: CardReviewEvent) async throws -> RecordOutcome

    /// Ends the session and projects its events in one write. Idempotent.
    func endSession(_ id: PracticeSession.ID, at date: Date) async throws -> ProjectionReport

    func recalculate(_ card: Card.ID) async throws -> CardProjection

    func session(_ id: PracticeSession.ID) async throws -> PracticeSession?
    func projection(of card: Card.ID) async throws -> CardProjection?
    func reviewEvents(of card: Card.ID) async throws -> [CardReviewEvent]
}

extension ReviewStore {
    public func record(_ attempt: PendingAttempt) async throws -> RecordOutcome {
        switch attempt {
        case .card(let event): try await record(event)
        case .exercise(let event): try await record(event)
        }
    }

    /// Existing callers continue to open Flashcards sessions.
    public func openSession(_ id: PracticeSession.ID, deck: Deck.ID, at date: Date) async throws -> OpenedSession {
        try await openSession(id, deck: deck, mode: .flashcards, at: date)
    }
}

import Foundation

/// Stored session modes; do not renumber.
public enum PracticeMode: Int, Codable, Hashable, Sendable {
    case flashcards = 0
    case mixed = 1
}

public enum PracticeSource: Codable, Hashable, Sendable {
    case deck(Deck.ID)
    case mix(PracticeMix.ID)
}

/// One practice period. A session left open by a terminated app ends before the next one opens.
public struct PracticeSession: Identifiable, Hashable, Sendable {
    public enum Status: Int, Hashable, Sendable {
        case open = 0
        case ended = 1
    }

    public let id: UUID
    public let source: PracticeSource
    public let mode: PracticeMode
    public let openedAt: Date
    public var endedAt: Date?

    public var status: Status { endedAt == nil ? .open : .ended }

    public init(
        id: UUID = UUID(), deckID: Deck.ID, mode: PracticeMode = .flashcards, openedAt: Date, endedAt: Date? = nil
    ) {
        self.init(id: id, source: .deck(deckID), mode: mode, openedAt: openedAt, endedAt: endedAt)
    }

    public init(
        id: UUID = UUID(), source: PracticeSource, mode: PracticeMode, openedAt: Date, endedAt: Date? = nil
    ) {
        self.id = id
        self.source = source
        self.mode = mode
        self.openedAt = Date(milliseconds: openedAt.milliseconds)
        self.endedAt = endedAt.map { Date(milliseconds: $0.milliseconds) }
    }
}

public struct QueueCandidate: Hashable, Sendable {
    public let cardID: Card.ID
    public let due: Date

    public init(cardID: Card.ID, due: Date) {
        self.cardID = cardID
        self.due = due
    }
}

/// Built once per session; answers don't reorder it. No Again re-insertion, daily new-card limit, or undo yet.
public enum StudyQueue {
    public static let sessionLimit = 22

    /// Remaining slots in the round, always within zero and the session limit.
    public static func remainingCapacity(afterAnswering count: Int) -> Int {
        if count <= 0 { return sessionLimit }
        if count >= sessionLimit { return 0 }
        return sessionLimit - count
    }

    /// Due cards, earliest first, one per note; overflow and siblings wait for a later session.
    public static func build(
        from candidates: [QueueCandidate], now: Date, limit: Int = StudyQueue.sessionLimit
    ) -> [Card.ID] {
        guard limit > 0 else { return [] }
        var notes = Set<Note.ID>()
        return
            candidates
            .filter { $0.due <= now }
            .sorted { ($0.due, $0.cardID) < ($1.due, $1.cardID) }
            .filter { notes.insert($0.cardID.noteID).inserted }
            .prefix(limit)
            .map(\.cardID)
    }
}

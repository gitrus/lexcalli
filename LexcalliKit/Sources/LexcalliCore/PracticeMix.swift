import Foundation

public struct PracticeMix: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    /// Membership and rotation order; archive status does not change membership.
    public var deckIDs: [Deck.ID]

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var isValid: Bool { !trimmedName.isEmpty && deckIDs.count >= 2 && Set(deckIDs).count == deckIDs.count }

    public init(id: UUID = UUID(), name: String, deckIDs: [Deck.ID]) {
        self.id = id
        self.name = name
        self.deckIDs = deckIDs
    }
}

public enum PracticeMixError: Error, LocalizedError {
    case missingMix
    case invalidMix

    public var errorDescription: String? {
        switch self {
        case .missingMix: String(localized: "This Mix no longer exists.")
        case .invalidMix: String(localized: "Name the Mix and choose at least two different decks.")
        }
    }
}

public protocol PracticeMixStore: Sendable {
    var mixConfiguration: PracticeMixConfiguration { get }
    func mixes() -> AsyncThrowingStream<[PracticeMix], any Error>
    func save(_ mix: PracticeMix) async throws
    func openMixSession(
        _ id: PracticeSession.ID, mix: PracticeMix.ID, mode: PracticeMode, at date: Date
    ) async throws -> OpenedSession
}

/// Deck queues are already ordered, due-only, and limited to one card per note.
public enum PracticeMixQueue {
    public struct MemberQueue: Sendable {
        public let deckID: Deck.ID
        public let cards: [Card.ID]
        public let exercisesUnlocked: Bool

        public init(deckID: Deck.ID, cards: [Card.ID], exercisesUnlocked: Bool) {
            self.deckID = deckID
            self.cards = cards
            self.exercisesUnlocked = exercisesUnlocked
        }
    }

    public static func select<R: RandomNumberGenerator>(
        from members: [MemberQueue], configuration: PracticeMixConfiguration, using random: inout R
    ) -> (counts: [Int], items: [SessionQueueItem], firstDeferredPosition: Int?) {
        let eligible = members.map { $0.cards.count }
        let planned = counts(for: eligible, configuration: configuration)
        let firstDeferredPosition = eligible.indices.first {
            planned[$0] == 0 && eligible[$0] >= configuration.minimumPerDeck
        }
        let selected = zip(members, planned).flatMap { member, count in
            member.cards.prefix(count).map { card in
                SessionQueueItem(cardID: card, deckID: member.deckID, exercisesUnlocked: member.exercisesUnlocked)
            }
        }
        return (planned, selected.shuffled(using: &random), firstDeferredPosition)
    }

    public static func rotated(_ deckIDs: [Deck.ID], startingAt cursor: Deck.ID?) -> [Deck.ID] {
        guard let cursor, let index = deckIDs.firstIndex(of: cursor) else { return deckIDs }
        return Array(deckIDs[index...] + deckIDs[..<index])
    }

    /// Advance across the starting order, not the shuffled order or the learner's last answer.
    public static func nextDeck(
        after considered: [(id: Deck.ID, planned: Int)], firstDeferredPosition: Int?,
        credited: Set<Deck.ID>, currentMembers: [Deck.ID]
    ) -> Deck.ID? {
        guard let last = considered.lastIndex(where: { $0.planned > 0 }) else { return nil }
        let unanswered = considered.first { $0.planned > 0 && !credited.contains($0.id) }?.id
        let deferred = firstDeferredPosition.flatMap { considered.indices.contains($0) ? considered[$0].id : nil }
        let start = unanswered ?? deferred ?? considered[(last + 1) % considered.count].id
        return rotated(considered.map(\.id), startingAt: start).first(where: currentMembers.contains)
            ?? currentMembers.first
    }

    /// Reserve each deck's minimum before topping up admitted decks, one at a time.
    public static func counts(for eligible: [Int], configuration: PracticeMixConfiguration) -> [Int] {
        let minimumPerDeck = configuration.minimumPerDeck
        var counts = Array(repeating: 0, count: eligible.count)
        var remaining = StudyQueue.sessionLimit
        for index in eligible.indices where eligible[index] >= minimumPerDeck && remaining >= minimumPerDeck {
            counts[index] = minimumPerDeck
            remaining -= minimumPerDeck
        }
        while remaining > 0 {
            let fillable = counts.indices.filter { counts[$0] > 0 && counts[$0] < eligible[$0] }
            guard !fillable.isEmpty else { break }
            for index in fillable.prefix(remaining) {
                counts[index] += 1
                remaining -= 1
            }
        }
        return counts
    }
}

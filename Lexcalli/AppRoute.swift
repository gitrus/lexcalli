import LexcalliCore
import SwiftUI

/// Every pushed screen. Routes carry identities, not models: destinations observe their content. A deck's name
/// comes along only as the title to show while it loads, so the title doesn't arrive late.
enum AppRoute: Hashable, Codable {
    case deck(Deck.ID, name: String)
    case archivedDecks
    case word(Note.ID, deck: Deck.ID)
    case practice(deck: Deck.ID, name: String)
    case mixedPractice(deck: Deck.ID, name: String)
    case mixPractice(PracticeMix.ID, name: String, mode: PracticeMode)
    case settings(SettingsPage)

    @ViewBuilder
    var destination: some View {
        switch self {
        case .deck(let id, let name): DeckView(deckID: id, name: name)
        case .archivedDecks: ArchivedDecksView()
        case .word(let id, let deckID): WordView(noteID: id, deckID: deckID)
        case .practice(let deckID, let name): PracticeSessionView(deckID: deckID, name: name)
        case .mixedPractice(let deckID, let name): PracticeSessionView(deckID: deckID, name: name, mode: .mixed)
        case .mixPractice(let id, let name, let mode): PracticeSessionView(source: .mix(id), name: name, mode: mode)
        case .settings(.cards): CardSettingsView()
        case .settings(.appearance): AppearanceSettingsView()
        case .settings(.about): AboutView()
        }
    }
}

extension View {
    /// Apply once per navigation stack.
    func appRouteDestinations() -> some View {
        // Lists draw their own background over this one.
        navigationDestination(for: AppRoute.self) { $0.destination.containerBackground(.paper, for: .navigation) }
    }
}

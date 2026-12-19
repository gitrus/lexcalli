import LexcalliCore
import SwiftUI

struct PracticeView: View {
    let open: (AppRoute) -> Void
    @Environment(\.library) private var library
    @Environment(\.practice) private var configuration
    @State private var decks: Observed<[DeckSummary]> = .loading
    @State private var mixes: Observed<[PracticeMix]> = .loading
    @State private var editing: PracticeMix?

    var body: some View {
        List {
            PracticeMixSection(
                mixes: mixes, activeDeckCount: decks.value.map { $0.filter { !$0.isArchived }.count }, open: open,
                edit: { editing = $0 })
            if shownDecks.isEmpty {
                Section("Decks") {
                    switch decks {
                    case .loading: ProgressView()
                    case .failed(let message): LoadFailureView(title: "Decks Unavailable", message: message)
                    case .value(let decks):
                        ContentUnavailableView(
                            "Nothing to Practice", systemImage: "brain.head.profile",
                            description: decks.isEmpty
                                ? Text("Words from your decks will appear here.")
                                : Text("Your decks are archived. Unarchive one in Decks to practice it.")
                        )
                    }
                }
            }
            ForEach(shownDecks) { deck in
                PracticeDeckSection(deck: deck, first: deck.id == shownDecks.first?.id, open: open)
            }
        }
        .listSectionSpacing(sectionSpacing)
        .paperGroupedBackground()
        .navigationTitle("Practice")
        .observe({ [decks = library.decks] in decks.deckSummaries() }, id: 0, into: $decks)
        .observe({ [mixes = library.mixes] in mixes.mixes() }, id: 0, into: $mixes)
        .sheet(item: $editing) { mix in
            PracticeMixEditor(mix: mix, decks: decks.value ?? [])
        }
    }

    private var shownDecks: [DeckSummary] { decks.value?.filter { !$0.isArchived } ?? [] }

    private var sectionSpacing: ListSectionSpacing {
        let count = shownDecks.count
        if count >= 5 { return .custom(configuration.denseDeckSectionSpacing) }
        if count > 3 { return .custom(configuration.compactDeckSectionSpacing) }
        return .default
    }
}

private struct PracticeMixSection: View {
    let mixes: Observed<[PracticeMix]>
    let activeDeckCount: Int?
    let open: (AppRoute) -> Void
    let edit: (PracticeMix) -> Void
    @Environment(\.practice) private var configuration

    var body: some View {
        Section("Mixes") {
            switch mixes {
            case .loading: ProgressView()
            case .failed(let message): LoadFailureView(title: "Mixes Unavailable", message: message)
            case .value(let mixes):
                ForEach(mixes) { mix in
                    VStack(alignment: .leading, spacing: configuration.controlSpacing) {
                        HStack {
                            Text(mix.name).font(.headline)
                            Spacer()
                            Button("Edit") { edit(mix) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Edit \(mix.name)")
                        }
                        PracticeModeButtons(
                            name: mix.name, key: "mix.\(mix.id.uuidString)", exercisesUnlocked: true,
                            flashcards: { open(.mixPractice(mix.id, name: mix.name, mode: .flashcards)) },
                            exercises: { open(.mixPractice(mix.id, name: mix.name, mode: .mixed)) })
                    }
                }
                Button("Create Mix", systemImage: "plus") {
                    edit(PracticeMix(name: "", deckIDs: []))
                }
                .disabled((activeDeckCount ?? 0) < 2)
                if let activeDeckCount, activeDeckCount < 2 {
                    Text("Add or unarchive two decks to create a Mix.").foregroundStyle(.secondary)
                }
            }
        }
        .listRowBackground(Color.paper)
    }
}

/// Deck information stays separate from the explicit mode choices; saved history unlocks Exercises.
private struct PracticeDeckSection: View {
    let deck: DeckSummary
    let first: Bool
    let open: (AppRoute) -> Void
    @Environment(\.practice) private var configuration

    var body: some View {
        Section {
            DeckRow(progressOf: deck)
            PracticeModeButtons(
                name: deck.name, key: deck.id.uuidString, exercisesUnlocked: deck.hasCardReviews,
                flashcards: { open(.practice(deck: deck.id, name: deck.name)) },
                exercises: { open(.mixedPractice(deck: deck.id, name: deck.name)) })
        } header: {
            if first { Text("Decks") }
        } footer: {
            if !deck.hasCardReviews {
                Text("Complete a flashcard review to unlock Exercises.")
                    .font(configuration.modeHintFont)
            }
        }
        .listRowBackground(Color.paper)
    }
}

private struct PracticeModeButtons: View {
    let name: String
    let key: String
    let exercisesUnlocked: Bool
    let flashcards: () -> Void
    let exercises: () -> Void
    @Environment(\.practice) private var configuration

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: configuration.controlSpacing) { buttons }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: configuration.controlSpacing) { buttons }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.glass)
        .controlSize(configuration.exerciseControlSize)
    }

    @ViewBuilder private var buttons: some View {
        Button(action: flashcards) {
            Label("Flashcards", systemImage: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Flashcards — \(name)")
        .accessibilityIdentifier("practice.flashcards.\(key)")

        Button(action: exercises) {
            Label("Exercises", systemImage: "shuffle")
        }
        .disabled(!exercisesUnlocked)
        .accessibilityLabel("Exercises — \(name)")
        .accessibilityHint(exercisesUnlocked ? "" : "Complete a flashcard review to unlock Exercises.")
        .accessibilityIdentifier("practice.mixed.\(key)")
    }
}

#Preview {
    @Previewable @State var path: [AppRoute] = []
    NavigationStack(path: $path) {
        PracticeView { path.append($0) }
            .appRouteDestinations()
    }
    .environment(\.library, SampleLibrary.preview)
}

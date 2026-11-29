import LexcalliCore
import SwiftUI

struct DecksView: View {
    @Environment(\.library) private var library
    @State private var decks: Observed<[DeckSummary]> = .loading
    @State private var isPickingFile = false
    @State private var importRequest: DeckImportRequest?

    var body: some View {
        let shown = decks.value?.filter { !$0.isArchived } ?? []
        let archivedCount = decks.value?.count { $0.isArchived } ?? 0
        List {
            ForEach(shown) { deck in
                DeckListRow(deck: deck)
            }
            if archivedCount > 0 {
                Section {
                    NavigationLink(value: AppRoute.archivedDecks) {
                        Label("Archived", systemImage: "archivebox")
                            .badge(archivedCount)
                    }
                    .accessibilityIdentifier("decks.archived")
                }
                .listRowBackground(Color.paper)
            }
        }
        .overlay {
            switch decks {
            case .loading:
                ProgressView()
            case .failed(let message):
                LoadFailureView(title: "Decks Unavailable", message: message)
            case .value(let decks) where decks.isEmpty:
                ContentUnavailableView {
                    Label("No Decks Yet", systemImage: "rectangle.stack")
                } description: {
                    Text("Imported decks will appear here.")
                } actions: {
                    Button("Import Deck") { isPickingFile = true }
                }
            case .value:
                EmptyView()
            }
        }
        .paperGroupedBackground()
        .navigationTitle("Decks")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Deck", systemImage: "plus") { isPickingFile = true }
                    .accessibilityIdentifier("decks.import")
            }
        }
        .fileImporter(isPresented: $isPickingFile, allowedContentTypes: library.deckFileTypes) { result in
            importRequest = DeckImportRequest(file: result)
        }
        .sheet(item: $importRequest) { DeckImportView(request: $0) }
        .observe({ [decks = library.decks] in decks.deckSummaries() }, id: 0, into: $decks)
    }
}

/// Archived decks, out of the deck list and practice until the learner brings them back.
struct ArchivedDecksView: View {
    @Environment(\.library) private var library
    @State private var decks: Observed<[DeckSummary]> = .loading

    var body: some View {
        List(decks.value?.filter(\.isArchived) ?? []) { deck in
            DeckListRow(deck: deck)
        }
        .overlay {
            switch decks {
            case .loading:
                ProgressView()
            case .failed(let message):
                LoadFailureView(title: "Decks Unavailable", message: message)
            case .value(let decks) where !decks.contains(where: \.isArchived):
                ContentUnavailableView(
                    "No Archived Decks",
                    systemImage: "archivebox",
                    description: Text("Swipe a deck to archive it. Its words and progress are kept.")
                )
            case .value:
                EmptyView()
            }
        }
        .paperGroupedBackground()
        .navigationTitle("Archived")
        .observe({ [decks = library.decks] in decks.deckSummaries() }, id: 0, into: $decks)
    }
}

/// Opens the deck; a swipe or the context menu archives it, or brings it back when it's archived.
private struct DeckListRow: View {
    let deck: DeckSummary

    @Environment(\.library) private var library
    @State private var archiveFailure: String?

    var body: some View {
        NavigationLink(value: AppRoute.deck(deck.id, name: deck.name)) {
            DeckRow(languagesOf: deck)
        }
        .listRowBackground(Color.paper)
        .swipeActions { archiveButton.tint(.indigo) }
        .contextMenu { archiveButton }
        .alert(
            deck.isArchived ? LocalizedStringResource("Couldn't Unarchive Deck") : "Couldn't Archive Deck",
            item: $archiveFailure
        ) { _ in
        } message: { failure in
            Text(failure)
        }
    }

    private var archiveButton: some View {
        Button(
            deck.isArchived ? "Unarchive" : "Archive",
            systemImage: deck.isArchived ? "tray.and.arrow.up" : "archivebox"
        ) {
            Task { await setArchived(!deck.isArchived) }
        }
        .accessibilityIdentifier("deck.archive.\(deck.id.uuidString)")
    }

    private func setArchived(_ isArchived: Bool) async {
        do {
            try await library.decks.setArchived(isArchived, deck: deck.id)
        } catch ReviewStoreError.unknownDeck {
            archiveFailure = String(localized: "This deck no longer exists.")
        } catch {
            archiveFailure = error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack {
        DecksView()
            .appRouteDestinations()
    }
    .environment(\.library, SampleLibrary.preview)
}

#Preview("Empty") {
    NavigationStack {
        DecksView()
    }
    .environment(\.library, .unavailable)
}

import LexcalliCore
import SwiftUI

struct PracticeMixEditor: View {
    let mix: PracticeMix
    let decks: [DeckSummary]
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var selected: [Deck.ID]
    @State private var saving = false
    @State private var failure: String?

    init(mix: PracticeMix, decks: [DeckSummary]) {
        self.mix = mix
        self.decks = decks
        // The item-driven sheet owns these edits until Save.
        _name = State(initialValue: mix.name)
        _selected = State(initialValue: mix.deckIDs)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Mix name", text: $name)
                Section {
                    ForEach(decks.filter { !$0.isArchived || selected.contains($0.id) }) { deck in
                        Toggle(isOn: membership(of: deck.id)) {
                            if deck.isArchived {
                                Text("\(deck.name) (archived)")
                            } else {
                                Text(deck.name)
                            }
                        }
                        .accessibilityIdentifier("mix.member.\(deck.id.uuidString)")
                    }
                } header: {
                    Text("Decks")
                } footer: {
                    Text("Choose at least two decks. Archived decks stay in the Mix but are skipped during practice.")
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                }
            }
            .disabled(saving)
            .navigationTitle(mix.name.isEmpty ? "Create Mix" : "Edit Mix")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || !draft.isValid)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var draft: PracticeMix { PracticeMix(id: mix.id, name: name, deckIDs: selected) }

    private func membership(of id: Deck.ID) -> Binding<Bool> {
        Binding {
            selected.contains(id)
        } set: { include in
            if include, !selected.contains(id) { selected.append(id) }
            if !include { selected.removeAll { $0 == id } }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        failure = nil
        defer { saving = false }
        do {
            try await library.mixes.save(draft)
            dismiss()
        } catch {
            failure = error.localizedDescription
        }
    }
}

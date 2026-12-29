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
        // The item-driven sheet owns these edits until Save. Archived members stay selected but hidden, so
        // unarchiving a deck brings it back to its Mixes.
        _name = State(initialValue: mix.name)
        _selected = State(initialValue: mix.deckIDs)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Mix name", text: $name)
                Section {
                    ForEach(activeDecks) { deck in
                        Toggle(deck.name, isOn: membership(of: deck.id))
                            .accessibilityIdentifier("mix.member.\(deck.id.uuidString)")
                    }
                } header: {
                    Text("Decks")
                } footer: {
                    // A Form footer shows only its first view, and both hints can apply.
                    VStack(alignment: .leading) {
                        if !hasEnoughActiveDecks {
                            if activeDecks.count < 2 {
                                Text("Add or unarchive decks in Decks to choose at least two active decks.")
                            } else {
                                Text("Choose at least two active decks to save these deck selections.")
                            }
                        }
                        if decks.contains(where: { $0.isArchived && selected.contains($0.id) }) {
                            Text("Archived decks stay in this Mix.")
                        }
                    }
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
                        .disabled(saving || !canSave)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private var draft: PracticeMix {
        PracticeMix(id: mix.id, name: name, deckIDs: membershipChanged ? selected : mix.deckIDs)
    }

    private var membershipChanged: Bool { Set(selected) != Set(mix.deckIDs) }
    private var activeDecks: [DeckSummary] { decks.filter { !$0.isArchived } }
    private var hasEnoughActiveDecks: Bool { activeDecks.count(where: { selected.contains($0.id) }) >= 2 }

    private var canSave: Bool {
        let isRename = !membershipChanged && draft.trimmedName != mix.trimmedName
        return draft.isValid && (hasEnoughActiveDecks || isRename)
    }

    private func membership(of id: Deck.ID) -> Binding<Bool> {
        Binding {
            selected.contains(id)
        } set: { include in
            if include, !selected.contains(id) { selected.append(id) }
            if !include { selected.removeAll { $0 == id } }
        }
    }

    private func save() async {
        guard !saving, canSave else { return }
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

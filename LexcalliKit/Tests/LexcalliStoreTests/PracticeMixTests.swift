import Foundation
import GRDB
import LexcalliCore
import Testing

@testable import LexcalliStore

struct PracticeMixTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func reservesFivePerDeckBeforeFillingTheLastTwoSlots() {
        let configuration = PracticeMixConfiguration()
        #expect(PracticeMixQueue.counts(for: [7, 3, 5, 6, 8, 8], configuration: configuration) == [6, 0, 5, 6, 5, 0])
        #expect(PracticeMixQueue.counts(for: [5, 4, 5], configuration: configuration) == [5, 0, 5])
        #expect(PracticeMixQueue.counts(for: [0, 4], configuration: configuration) == [0, 0])
    }

    @Test func configuredMinimumControlsAdmissionAndTheDeferredTurn() async throws {
        let short = deck("Short", notes: 6)
        let members = (1...4).map { deck("Deck \($0)", notes: 7) }
        let configuration = PracticeMixConfiguration(minimumPerDeck: 7)
        let store = try DatabaseStore.inMemory(decks: members + [short], at: now, mixConfiguration: configuration)
        let ordered = [members[0], members[1], members[2], short, members[3]]
        let mix = PracticeMix(name: "Languages", deckIDs: ordered.map(\.id))
        try await store.save(mix)

        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        let byDeck = Dictionary(grouping: opened.items, by: \.deckID)
        #expect(store.mixConfiguration == configuration)
        #expect(opened.queue.count == 21)
        #expect(Set(byDeck.keys) == Set(members.prefix(3).map(\.id)))
        for items in byDeck.values {
            _ = try await store.record(review(items[0].cardID, in: opened))
        }
        _ = try await store.endSession(opened.session.id, at: now)
        let cursor = try await store.writer.read { database in
            try UUID.fetchOne(database, sql: "SELECT next_deck_id FROM practice_mix WHERE id = ?", arguments: [mix.id])
        }
        #expect(cursor == members[3].id)
    }

    @Test(arguments: [6, 7])
    func recoveryKeepsTheOriginalDeferredTurnWhenTheMinimumChanges(_ minimum: Int) async throws {
        let admitted = (1...3).map { deck("Admitted \($0)", notes: 7) }
        let short = (1...4).map { deck("Short \($0)", notes: 6) }
        let last = deck("Last", notes: 7)
        let decks = admitted + short + [last]
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "Lexcalli.sqlite")
        let store = try DatabaseStore.open(at: url, mixConfiguration: .init(minimumPerDeck: minimum))
        for deck in decks { try await store.save(deck, at: now) }
        let mix = PracticeMix(name: "Languages", deckIDs: decks.map(\.id))
        try await store.save(mix)

        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        let byDeck = Dictionary(grouping: opened.items, by: \.deckID)
        #expect(opened.items.count == 21)
        #expect(Set(byDeck.keys) == Set(admitted.map(\.id)))
        for deck in admitted {
            let item = try #require(byDeck[deck.id]?.first)
            _ = try await store.record(review(item.cardID, in: opened))
        }
        try store.close()

        let reopened = try DatabaseStore.open(at: url, mixConfiguration: .init(minimumPerDeck: 5))
        let next = try await reopened.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        #expect(next.recovered.endedSessions == [opened.session.id])
        #expect(next.recovered.projectedCards.count == admitted.count)
        #expect(next.items.count == 22)
        // Both openings pick the same cards, but minimum 7 skips the six-card decks instead of deferring them.
        let expected = minimum == 7 ? [last] + admitted : short
        #expect(Set(next.items.map(\.deckID)) == Set(expected.map(\.id)))
        try reopened.close()
    }

    @Test func capsTheSessionAndRotatesToTheDeferredDeck() async throws {
        let decks = (1...5).map { deck("Deck \($0)", notes: 9) }
        let store = try DatabaseStore.inMemory(decks: decks, at: now)
        let mix = PracticeMix(name: "Travel", deckIDs: decks.map(\.id))
        try await store.save(mix)
        var savedMixes = store.mixes().makeAsyncIterator()
        #expect(try await savedMixes.next() == [mix])

        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        #expect(opened.session.source == .mix(mix.id))
        #expect(opened.queue.count == 22)
        #expect(Set(opened.queue.map(\.noteID)).count == 22)
        let byDeck = Dictionary(grouping: opened.items, by: \.deckID)
        for (index, deck) in decks.prefix(4).enumerated() {
            let items = try #require(byDeck[deck.id])
            #expect(items.count == (index < 2 ? 6 : 5))
            let nextDue = StudyQueue.build(
                from: deck.notes.flatMap(\.cards).map {
                    QueueCandidate(cardID: $0.id, due: now)
                }, now: now)
            #expect(Set(items.map(\.cardID)) == Set(nextDue.prefix(items.count)))
            let event = review(items[0].cardID, in: opened)
            #expect(try await store.record(event) == .recorded)
            #expect(try await store.record(event) == .alreadyRecorded)
            await #expect(throws: ReviewStoreError.mixItemAlreadyAnswered(event.cardID)) {
                try await store.record(review(event.cardID, in: opened))
            }
        }
        #expect(byDeck[decks[4].id] == nil)

        let retry = try await store.openMixSession(opened.session.id, mix: mix.id, mode: .flashcards, at: now)
        #expect(retry.items == opened.items.filter { $0 != byDeck[$0.deckID]?.first })
        #expect(try await store.endSession(opened.session.id, at: now).projectedCards.count == 4)
        #expect(try await store.endSession(opened.session.id, at: now).endedSessions.isEmpty)

        let next = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        #expect(next.items.filter { $0.deckID == decks[4].id }.count == 6)
        #expect(!next.items.contains { $0.deckID == decks[3].id })
    }

    @Test func recoversFirstUnansweredTurnAndKeepsTheOpenSelectionAcrossEdits() async throws {
        let decks = [deck("A"), deck("B"), deck("C"), deck("D"), deck("E")]
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "Lexcalli.sqlite")
        let store = try DatabaseStore.open(at: url)
        for deck in decks { try await store.save(deck, at: now) }
        var mix = PracticeMix(name: "Before", deckIDs: decks.map(\.id))
        try await store.save(mix)
        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        let card = try #require(opened.items.first { $0.deckID == decks[2].id }?.cardID)
        let event = review(card, in: opened)
        _ = try await store.record(event)
        mix.name = "After"
        mix.deckIDs.remove(at: 1)
        try await store.save(mix)
        try await store.setArchived(true, deck: decks[3].id)
        let retry = try await store.openMixSession(opened.session.id, mix: mix.id, mode: .flashcards, at: now)
        #expect(retry.queue == opened.queue.filter { $0 != card })
        try store.close()

        let reopened = try DatabaseStore.open(at: url)
        var mixes = reopened.mixes().makeAsyncIterator()
        #expect(try await mixes.next() == [mix])
        let next = try await reopened.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        #expect(next.recovered.endedSessions == [opened.session.id])
        #expect(next.recovered.projectedCards == [card])
        let mixID = mix.id
        let cursor = try await reopened.writer.read { database in
            try UUID.fetchOne(database, sql: "SELECT next_deck_id FROM practice_mix WHERE id = ?", arguments: [mixID])
        }
        #expect(cursor == decks[0].id)
        #expect(!next.items.contains { [decks[1].id, decks[3].id].contains($0.deckID) })
        #expect(try await reopened.reviewEvents(of: card) == [event])
        try reopened.close()
    }

    @Test func reopeningSkipsANoteMovedToAnotherDeck() async throws {
        var greek = deck("Greek")
        var french = deck("French")
        let store = try DatabaseStore.inMemory(decks: [greek, french], at: now)
        let mix = PracticeMix(name: "Languages", deckIDs: [greek.id, french.id])
        try await store.save(mix)
        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .flashcards, at: now)
        let moved = greek.notes.removeFirst()
        french.notes.append(moved)
        try await store.save(greek, at: now)
        try await store.save(french, at: now)

        let retry = try await store.openMixSession(opened.session.id, mix: mix.id, mode: .flashcards, at: now)
        #expect(retry.items == opened.items.filter { $0.cardID.noteID != moved.id })
    }

    @Test func freezesUnlockAndRejectsCrossDeckExerciseOptions() async throws {
        // Given a Mix where only the Greek deck has a saved review
        let greek = deck("Greek")
        let french = deck("French")
        let store = try DatabaseStore.inMemory(decks: [greek, french], at: now)
        let warmup = try await store.openSession(UUID(), deck: greek.id, at: now)
        _ = try await store.record(review(warmup.queue[0], in: warmup))
        let mix = PracticeMix(name: "Languages", deckIDs: [greek.id, french.id])
        try await store.save(mix)

        // When
        let opened = try await store.openMixSession(UUID(), mix: mix.id, mode: .mixed, at: now)

        // Then
        #expect(opened.items.count == 10)
        #expect(opened.items.allSatisfy { $0.exercisesUnlocked == ($0.deckID == greek.id) })

        // When
        let fromB = opened.items.filter { $0.deckID == french.id }
        _ = try await store.record(review(fromB[0].cardID, in: opened))

        // Then the French deck is unlocked, but not for this round
        var summaries = store.deckSummaries().makeAsyncIterator()
        #expect(try await summaries.next()?.first { $0.id == french.id }?.hasCardReviews == true)
        let lockedNote = try #require(french.notes.first { $0.id == fromB[1].cardID.noteID })
        let lockedExercise = try writing(lockedNote, in: opened)
        await #expect(throws: ReviewStoreError.invalidExercise(lockedExercise.id)) {
            try await store.record(lockedExercise)
        }

        // When Pick-one offers options from another deck, then the answer is rejected
        let target = try #require(opened.items.first { $0.deckID == greek.id })
        let note = try #require(greek.notes.first { $0.id == target.cardID.noteID })
        let mixedOptions = [note, french.notes[0], french.notes[1]].map {
            PickOneOption(noteID: $0.id, answer: $0.meaning)
        }
        let prompt = PickOnePrompt(
            cardID: note.cards[0].id, question: note.term, expectedAnswer: note.meaning, options: mixedOptions)
        let invalid = ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now, attempt: .pickOne(prompt: prompt, selected: note.id))
        await #expect(throws: ReviewStoreError.invalidExercise(invalid.id)) { try await store.record(invalid) }

        // When
        let valid = try writing(note, in: opened)
        let saved = try await store.record(valid)
        let history = try await store.exerciseEvents(in: opened.session.id)
        let next = try await store.openMixSession(UUID(), mix: mix.id, mode: .mixed, at: now)

        // Then the answer schedules its card once, without a card log entry
        let assessed = valid.attempt.cardID
        #expect(saved == .recorded)
        #expect(history == [valid])
        #expect(next.recovered.projectedCards.contains(assessed))
        #expect(!next.recovered.needsRepair)
        #expect(try await store.projection(of: assessed)?.checkpoint?.eventCount == 1)
        #expect(try await store.reviewEvents(of: assessed).isEmpty)

        // Then
        #expect(next.items.contains { $0.deckID == french.id && $0.exercisesUnlocked })
    }

    @Test func skipsMembersWithFewerThanFiveDueCardsAndLeavesDeckPracticeAvailable() async throws {
        let short = deck("Short", notes: 4)
        let future = deck("Future")
        let store = try DatabaseStore.inMemory(decks: [short], at: now)
        try await store.save(future, at: now.addingTimeInterval(60))
        let mix = PracticeMix(name: "No round", deckIDs: [short.id, future.id])
        try await store.save(mix)
        let empty = try await store.openMixSession(UUID(), mix: mix.id, mode: .mixed, at: now)
        #expect(empty.queue.isEmpty)
        let standalone = try await store.openSession(UUID(), deck: short.id, at: now)
        #expect(standalone.queue.count == 4)
    }

    private func deck(_ name: String, notes: Int = 5) -> Deck {
        Deck(
            name: name, termLanguage: .init(identifier: "el"), meaningLanguage: .init(identifier: "en"),
            notes: (0..<notes).map { Note(term: "Term \($0)", meaning: "Meaning \($0)") })
    }

    private func review(_ card: Card.ID, in opened: OpenedSession) -> CardReviewEvent {
        CardReviewEvent(sessionID: opened.session.id, cardID: card, rating: .good, answeredAt: now)
    }

    private func writing(_ note: Note, in opened: OpenedSession) throws -> ExerciseEvent {
        let prompt = try #require(WritingExercise().prompt(for: note))
        return ExerciseEvent(
            sessionID: opened.session.id, answeredAt: now, attempt: .writing(prompt: prompt, response: note.term))
    }
}

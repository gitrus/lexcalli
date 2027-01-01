import Foundation
import LexcalliCore
import Observation

/// One session. Each answer becomes one event before any await and is resent on retry until acknowledged.
@Observable
final class PracticeModel {
    enum Phase: Equatable {
        /// Nothing is running: not opened yet, or the screen left while opening.
        case notStarted
        case opening
        case openFailed(String)
        case studying
        case finishing
        case finished(reviewed: Int)
    }

    nonisolated struct CurrentCard: Equatable, Sendable {
        let id: Card.ID
        let note: Note
        let termLanguage: Locale.Language
        let meaningLanguage: Locale.Language
    }

    private(set) var phase = Phase.notStarted
    var current: CurrentCard? {
        guard let prompt = run?.currentPrompt, let content = cards[prompt.cardID.noteID] else { return nil }
        return CurrentCard(
            id: prompt.cardID, note: content.note, termLanguage: content.termLanguage,
            meaningLanguage: content.meaningLanguage)
    }
    var currentPrompt: ExercisePrompt? { run?.currentPrompt }
    /// Writing asks for the term, regardless of the queued card's direction.
    var writingLanguage: Locale.Language? { current?.termLanguage }
    var feedback: ExerciseFeedback? { run?.feedback }
    var hasPendingAnswer: Bool { run?.pending != nil }
    var hasLostAnswer: Bool { run?.hasLostAnswer == true }
    var acceptsAnswer: Bool {
        phase == .studying && !isSaving && failure == nil && !hasPendingAnswer && feedback == nil
    }
    var flashcardsReviewed: Int { run?.flashcardsReviewed ?? 0 }
    var exercisesCompleted: Int { run?.exercisesCompleted ?? 0 }
    let mode: PracticeMode
    private(set) var deckName: String
    var progress: (answered: Int, total: Int) { (run?.answeredCount ?? 0, run?.items.count ?? 0) }
    var currentPosition: Int {
        guard let run else { return 0 }
        return run.position + (run.current == nil ? 0 : 1)
    }
    /// A command is running; others wait.
    private(set) var isSaving = false
    /// `retry()` repeats the failed command.
    private(set) var failure: String?
    /// Cards behind their events after projection, until recalculated.
    private(set) var needsRepair: [Card.ID] = []

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let source: PracticeSource
    /// Reused when retrying a lost open.
    @ObservationIgnored private let sessionID = UUID()
    private var run: PracticeRun?
    @ObservationIgnored private var cards: [Note.ID: CurrentCard] = [:]
    @ObservationIgnored private var failedCommand: Command?

    private enum Command {
        case save, finish, recalculate
    }

    init(library: Library, source: PracticeSource, deckName: String, mode: PracticeMode) {
        self.library = library
        self.source = source
        self.deckName = deckName
        self.mode = mode
    }

    /// The store first ends and projects every session left open, so the caller's task must be cancelled when the
    /// screen leaves: a late open would end the session that replaced this one.
    func open() async {
        switch phase {
        case .notStarted, .openFailed: break
        case .opening, .studying, .finishing, .finished: return
        }
        phase = .opening
        do {
            let opened: OpenedSession
            var decks: [Deck.ID: Deck] = [:]
            switch source {
            case .deck(let deckID):
                let deck = try await loadDeck(deckID)
                decks[deckID] = deck
                deckName = deck.name
                opened = try await library.reviews.openSession(sessionID, deck: deckID, mode: mode, at: .now)
            case .mix(let id):
                opened = try await library.mixes.openMixSession(sessionID, mix: id, mode: mode, at: .now)
                for deckID in Set(opened.items.map(\.deckID)) { decks[deckID] = try await loadDeck(deckID) }
            }
            let (prepared, content) = try await Self.prepareRun(opened, decks: decks, engines: library.exerciseEngines)
            try Task.checkCancellation()
            cards = content
            run = prepared
            needsRepair = opened.recovered.needsRecalculation + opened.recovered.failedCards
            phase = .studying
        } catch {
            // A cancelled deck load reports a missing deck, so ask the task rather than the error.
            guard !Task.isCancelled else {
                phase = .notStarted
                return
            }
            phase = .openFailed(error.localizedDescription)
            return
        }
        await finishIfDone()
    }

    func answer(_ rating: Rating) async {
        await submit(.flashcard(rating))
    }

    func answerExercise(_ response: ExerciseResponse) async {
        if case .flashcard = response { return }
        await submit(response)
    }

    private func submit(_ response: ExerciseResponse) async {
        guard phase == .studying, !isSaving, failure == nil, var run else { return }
        let attempt: PendingAttempt?
        switch response {
        case .flashcard(let rating): attempt = run.answer(rating, at: .now).map(PendingAttempt.card)
        case .writing, .pickOne, .matchPairs:
            attempt = run.answerExercise(response, at: .now).map(PendingAttempt.exercise)
        }
        guard let attempt else { return }
        // Kept before awaiting, so a retry resends exactly this event.
        self.run = run
        await save(attempt)
        await finishIfDone()
    }

    func continueAfterFeedback() async {
        guard phase == .studying, !isSaving, failure == nil,
            run?.continueAfterFeedback() == true
        else { return }
        await finishIfDone()
    }

    func retry() async {
        guard !isSaving else { return }
        if let pending = run?.pending, phase == .studying {
            await save(pending)
            await finishIfDone()
        } else if failedCommand == .finish {
            await finish()
        } else if failedCommand == .recalculate {
            await recalculate()
        }
    }

    /// Waits for the pending answer first.
    func finish() async {
        guard phase == .studying, !isSaving else { return }
        if let pending = run?.pending {
            await save(pending)
            guard run?.pending == nil else { return }
        }
        phase = .finishing
        failure = nil
        do {
            let report = try await library.reviews.endSession(sessionID, at: .now)
            var known = Set(needsRepair)
            needsRepair += (report.needsRecalculation + report.failedCards).filter { known.insert($0).inserted }
            showEnded(at: .now)
        } catch {
            // Stays open; the next open recovers it.
            phase = .studying
            fail(.finish, String(localized: "Couldn't finish the session. \(error.localizedDescription)"))
        }
    }

    func recalculate() async {
        guard !isSaving, !needsRepair.isEmpty else { return }
        isSaving = true
        failure = nil
        defer { isSaving = false }
        do {
            while let card = needsRepair.first {
                _ = try await library.reviews.recalculate(card)
                needsRepair.removeFirst()
            }
            failedCommand = nil
        } catch {
            fail(.recalculate, String(localized: "Couldn't recalculate. \(error.localizedDescription)"))
        }
    }

    /// Nothing left to answer ends the session, so the summary needs no separate Finish.
    private func finishIfDone() async {
        guard let run, run.isComplete, run.pending == nil, run.feedback == nil else { return }
        await finish()
    }

    private func showEnded(at date: Date) {
        run?.end(at: date)
        failedCommand = nil
        phase = .finished(reviewed: flashcardsReviewed)
    }

    private func fail(_ command: Command, _ message: String) {
        failedCommand = command
        failure = message
    }

    private func save(_ attempt: PendingAttempt) async {
        isSaving = true
        failure = nil
        defer { isSaving = false }
        do {
            _ = try await library.reviews.record(attempt)
            run?.acknowledge(attempt.id)
            failedCommand = nil
        } catch ReviewStoreError.sessionNotOpen {
            showEnded(at: .now)
        } catch {
            fail(.save, String(localized: "Couldn't save your answer. \(error.localizedDescription)"))
        }
    }

    private func loadDeck(_ id: Deck.ID) async throws -> Deck {
        var observation = library.decks.deck(id).makeAsyncIterator()
        guard let deck = try await observation.next() ?? nil else { throw ReviewStoreError.unknownDeck(id) }
        return deck
    }

    @concurrent private static func prepareRun(
        _ opened: OpenedSession, decks: [Deck.ID: Deck], engines: ExerciseEnginesByMode
    ) async throws -> (PracticeRun, [Note.ID: CurrentCard]) {
        var random = SystemRandomNumberGenerator()
        let run = try PracticeRun(opened: opened, decks: decks, engines: engines, using: &random)
        var cards: [Note.ID: CurrentCard] = [:]
        for item in opened.items {
            guard let deck = decks[item.deckID], let note = deck.notes.first(where: { $0.id == item.cardID.noteID })
            else { throw ReviewStoreError.unknownCard(item.cardID) }
            cards[note.id] = CurrentCard(
                id: item.cardID, note: note, termLanguage: deck.termLanguage, meaningLanguage: deck.meaningLanguage)
        }
        return (run, cards)
    }
}

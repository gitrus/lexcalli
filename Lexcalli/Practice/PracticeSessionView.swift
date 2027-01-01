import LexcalliCore
import SwiftUI

struct PracticeSessionView: View {
    let source: PracticeSource
    /// Shown until the deck loads.
    let name: String
    let mode: PracticeMode

    init(deckID: Deck.ID, name: String, mode: PracticeMode = .flashcards) {
        self.init(source: .deck(deckID), name: name, mode: mode)
    }

    init(source: PracticeSource, name: String, mode: PracticeMode) {
        self.source = source
        self.name = name
        self.mode = mode
    }

    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.practice) private var configuration
    @State private var model: PracticeModel?
    /// Try Again starts a new attempt, so the screen's task owns every open and leaving cancels it.
    @State private var openAttempt = 0
    @State private var answerHapticTap = AnswerHapticTap()

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                ProgressView()
            }
        }
        // Outside the card, so failures stay visible after the last card.
        .safeAreaInset(edge: .bottom) {
            if let model { PracticeStatus(model: model) }
        }
        .sensoryFeedback(trigger: answerHapticTap) { _, tap in tap.feedback }
        // Restarts per feedback, so leaving or continuing cuts the rhythm short.
        .task(id: model?.feedback) {
            guard let isRight = model?.feedback.flatMap(\.isRightAnswer) else { return }
            for feedback in isRight ? configuration.correctAnswerHaptic : configuration.wrongAnswerHaptic {
                answerHapticTap = AnswerHapticTap(count: answerHapticTap.count + 1, feedback: feedback)
                do { try await Task.sleep(for: configuration.answerHapticSpacing) } catch { return }
            }
        }
        .navigationTitle(model?.deckName ?? name)
        .navigationBarTitleDisplayMode(.inline)
        // Leaving goes through Finish, which stays in the bar from the first frame.
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Leaves at once, unless the summary has repairs to offer or a lost answer to report; it's
                // otherwise for sessions that run out of cards.
                Button("Finish", systemImage: "xmark") {
                    Task {
                        if let model, model.phase == .studying {
                            await model.finish()
                            guard case .finished = model.phase, model.needsRepair.isEmpty, model.failure == nil,
                                !model.hasLostAnswer
                            else { return }
                        }
                        dismiss()
                    }
                }
                // Leaving while opening cancels it; the next open ends and projects a session already committed.
                .disabled(model?.isSaving == true || model?.phase == .finishing)
            }
        }
        .task(id: openAttempt) {
            if model == nil { model = PracticeModel(library: library, source: source, deckName: name, mode: mode) }
            await model?.open()
        }
    }

    @ViewBuilder
    private func content(_ model: PracticeModel) -> some View {
        switch model.phase {
        case .notStarted, .opening:
            ProgressView()
        case .openFailed(let message):
            ContentUnavailableView {
                Label("Couldn't Start Practice", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { openAttempt += 1 }
            }
        case .studying, .finishing:
            if let card = model.current {
                VStack(spacing: configuration.controlSpacing) {
                    Text("\(model.currentPosition) of \(model.progress.total)")
                        .font(configuration.progressFont)
                        .foregroundStyle(.secondary)
                    // Input/reveal state belongs to this frozen prompt, never a redraw.
                    switch model.currentPrompt {
                    case .flashcard:
                        PracticeCardView(card: card, model: model).id(card.id)
                    case .writing(let prompt):
                        WritingExerciseView(prompt: prompt, model: model).id(prompt.cardID)
                    case .pickOne(let prompt):
                        PickOneExerciseView(prompt: prompt, model: model).id(prompt.cardID)
                    case .matchPairs(let prompt):
                        MatchPairsExerciseView(prompt: prompt, model: model).id(prompt.cardID)
                    case nil:
                        ProgressView()
                    }
                }
                .padding()
            } else if model.phase == .finishing {
                ProgressView()
            } else {
                // Only after ending failed; the status bar offers Try Again.
                ContentUnavailableView(
                    "All Cards Answered", systemImage: "checkmark.circle",
                    description: Text("Your answers are saved."))
            }
        case .finished(let reviewed):
            ContentUnavailableView {
                if model.hasLostAnswer {
                    Label("Session Ended", systemImage: "exclamationmark.triangle")
                } else if model.progress.total == 0 {
                    Label("Nothing Due", systemImage: "checkmark.circle")
                } else {
                    Label("Session Complete", systemImage: "checkmark.seal")
                }
            } description: {
                if model.hasLostAnswer { Text("Your last answer wasn't saved. Earlier answers are saved.") }
                summary(model, reviewed: reviewed)
            } actions: {
                Button {
                    dismiss()
                } label: {
                    Text("Done").frame(minWidth: configuration.doneMinWidth)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
            }
        }
    }

    @ViewBuilder private func summary(_ model: PracticeModel, reviewed: Int) -> some View {
        if model.progress.total == 0 {
            switch source {
            case .deck: Text("No cards in this deck are due now.")
            case .mix:
                Text("A deck needs \(library.mixes.mixConfiguration.minimumPerDeck) due cards to join a Mix.")
                Text("You can still practice individual decks.")
            }
        } else if mode == .mixed {
            VStack {
                Text("Exercises completed: \(model.exercisesCompleted)")
                Text("Flashcards reviewed: \(reviewed)")
                if model.exercisesCompleted > 0 {
                    Text("Writing and Pick-one schedule the card they test. Match pairs does not change scheduling.")
                }
            }
        } else {
            Text("^[\(reviewed) card](inflect: true) reviewed.")
        }
    }
}

private struct PracticeStatus: View {
    let model: PracticeModel

    @Environment(\.practice) private var configuration

    var body: some View {
        VStack(spacing: configuration.controlSpacing) {
            if let failure = model.failure {
                Text(failure)
                Button("Try Again") { Task { await model.retry() } }
                    .disabled(model.isSaving)
            } else if !model.needsRepair.isEmpty {
                Text("^[\(model.needsRepair.count) card](inflect: true) couldn't be scheduled from its history.")
                Button("Recalculate") { Task { await model.recalculate() } }
                    .disabled(model.isSaving)
            }
        }
        .font(configuration.failureFont)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
    }
}

/// The latest tap of an answer haptic; the count makes a repeated tap a new value.
private struct AnswerHapticTap: Equatable {
    var count = 0
    var feedback: SensoryFeedback?
}

extension ExerciseFeedback {
    /// Haptics only, not a grade: a self-rated flashcard has no right answer, and Writing passes accent- and
    /// case-only differences, as its planned Good and Hard grades will.
    fileprivate var isRightAnswer: Bool? {
        switch self {
        case .flashcard: nil
        case .writing(let parts): !parts.contains { $0.kind == .difference }
        case .pickOne(let selected, let correct): selected == correct
        case .matchPairs(let evaluation): evaluation.correct.count == evaluation.pairing.count
        }
    }
}

private struct PracticeCardView: View {
    let card: PracticeModel.CurrentCard
    let model: PracticeModel

    @State private var isFlipped = false
    @State private var isRevealed = false
    @Environment(\.library) private var library
    @Environment(\.practice) private var configuration
    @AppStorage(PreferenceKey.cardSerifText) private var serifText = false
    @AppStorage(PreferenceKey.cardShowsTranscription) private var showsTranscription = true
    @AppStorage(PreferenceKey.cardSpeaksMissingAudio) private var speaksMissingAudio = true

    var body: some View {
        let sides = card.note.sides(
            card.id.direction, termLanguage: card.termLanguage, meaningLanguage: card.meaningLanguage,
            media: library.media, showsTranscription: showsTranscription, speaksMissingAudio: speaksMissingAudio)
        VStack(spacing: configuration.controlSpacing) {
            // Not rendered until revealed, so VoiceOver can't read it early.
            FlashCard(front: sides.front, back: isRevealed ? sides.back : CardSide(text: ""), isFlipped: $isFlipped)
                .fontDesign(serifText ? .serif : nil)

            if isRevealed {
                ratings
            } else {
                Button {
                    isRevealed = true
                    isFlipped = true
                } label: {
                    Text("Show Answer").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        }
        .onChange(of: isFlipped) { _, isFlipped in
            guard isFlipped else { return }
            isRevealed = true
        }
        .onChange(of: isRevealed) {
            AccessibilityNotification.Announcement(sides.back.text).post()
        }
    }

    /// One row, or two when titles don't fit on one line; titles never wrap.
    private var ratings: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: configuration.controlSpacing) {
                ForEach([Rating.again, .hard, .good], id: \.self, content: ratingButton)
            }
            Grid(horizontalSpacing: configuration.controlSpacing, verticalSpacing: configuration.controlSpacing) {
                GridRow {
                    ratingButton(.again)
                    ratingButton(.hard)
                }
                GridRow {
                    ratingButton(.good)
                        .gridCellColumns(2)
                }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        // A pending answer is resent through Try Again, never replaced.
        .disabled(model.isSaving || model.failure != nil || model.phase != .studying)
    }

    private func ratingButton(_ rating: Rating) -> some View {
        Button {
            Task { await model.answer(rating) }
        } label: {
            Text(rating.title)
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
                .foregroundStyle(rating.accentShare > 0.5 ? Color.white : Color.accentColor)
        }
        // From white for Again to the accent for Good.
        .buttonStyle(.glass(.regular.tint(Color.white.mix(with: .accentColor, by: rating.accentShare))))
        .accessibilityHint(rating.hint)
    }
}

extension Rating {
    /// 0 for Again through 1 for Good; Easy is not shown.
    var accentShare: Double {
        Double(min(rawValue, Rating.good.rawValue) - Rating.again.rawValue)
            / Double(Rating.good.rawValue - Rating.again.rawValue)
    }

    var title: LocalizedStringKey {
        switch self {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }

    var hint: LocalizedStringKey {
        switch self {
        case .again: "You didn't remember it"
        case .hard: "You remembered it with difficulty"
        case .good: "You remembered it"
        case .easy: "You remembered it easily"
        }
    }
}

#Preview {
    NavigationStack {
        PracticeSessionView(deckID: SampleLibrary.previewDecks[0].id, name: SampleLibrary.previewDecks[0].name)
    }
    .environment(\.library, SampleLibrary.preview)
}

/// Mix queue settings shared by selection, rotation and the Practice screen.
public struct PracticeMixConfiguration: Equatable, Sendable {
    public let minimumPerDeck: Int

    public init(minimumPerDeck: Int = 5) {
        precondition((1...StudyQueue.sessionLimit).contains(minimumPerDeck))
        self.minimumPerDeck = minimumPerDeck
    }
}

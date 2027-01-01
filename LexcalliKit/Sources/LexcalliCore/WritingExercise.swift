import Foundation

/// A writing prompt snapshots the displayed question and expected answer for a single card.
public struct WritingPrompt: Hashable, Sendable {
    public let cardID: Card.ID
    public let question: String
    public let expectedAnswer: String

    public init(cardID: Card.ID, question: String, expectedAnswer: String) {
        self.cardID = cardID
        self.question = question
        self.expectedAnswer = expectedAnswer
    }
}

/// Writing always asks for the term, regardless of the direction selected by the due queue.
public struct WritingExercise: Sendable {
    public init() {}

    public func prompt(for note: Note) -> WritingPrompt? {
        guard accepts(note.meaning), accepts(note.term) else { return nil }
        return WritingPrompt(
            cardID: Card.ID(noteID: note.id, direction: .reverse),
            question: note.meaning,
            expectedAnswer: note.term
        )
    }

    /// Reject blank input without changing the text that will be saved.
    public func accepts(_ response: String) -> Bool {
        !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func grade(expected: String, response: String) -> ExerciseGrade {
        let expected = Self.normalize(expected)
        let response = Self.normalize(response)
        guard !expected.isEmpty, !response.isEmpty else { return .again }
        if expected == response { return .good }
        // Don't interpret slashes as alternative answers.
        guard !expected.contains("/") else { return .again }

        let locale = Locale(identifier: "en_US_POSIX")
        let left = Array(expected.folding(options: .diacriticInsensitive, locale: locale))
        let right = Array(response.folding(options: .diacriticInsensitive, locale: locale))
        let limit = max(1, left.count / 5)
        guard abs(left.count - right.count) <= limit else { return .again }
        return Self.editDistance(left, right) <= limit ? .hard : .again
    }

    private static func normalize(_ text: String) -> String {
        var normalized = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        while let last = normalized.last, last.isWhitespace || "!.?;,".contains(last) {
            normalized.removeLast()
        }
        return normalized
    }

    private static func editDistance(_ expected: [Character], _ response: [Character]) -> Int {
        var previous = Array(0...response.count)
        var current = previous
        for (row, left) in expected.enumerated() {
            current[0] = row + 1
            for (column, right) in response.enumerated() {
                current[column + 1] = min(
                    current[column] + 1, previous[column + 1] + 1,
                    previous[column] + (left == right ? 0 : 1))
            }
            swap(&previous, &current)
        }
        return previous[response.count]
    }
}

/// An aligned comparison, not a correctness grade. Only leading/trailing whitespace is ignored;
/// the prompt snapshot and saved answer retain their original text.
public enum WritingComparison {
    public enum Kind: Hashable, Sendable {
        case match
        case softDifference
        case difference
    }

    public struct Part: Hashable, Sendable {
        public let kind: Kind
        public let expected: String
        public let response: String

        public init(kind: Kind, expected: String, response: String) {
            self.kind = kind
            self.expected = expected
            self.response = response
        }
    }

    public static func compare(expected: String, response: String) -> [Part] {
        let left = Array(expected.trimmingCharacters(in: .whitespacesAndNewlines)).map(String.init)
        let right = Array(response.trimmingCharacters(in: .whitespacesAndNewlines)).map(String.init)
        // Edit distance gives a stable alignment and retains insertions and deletions.
        var distance = Array(repeating: Array(repeating: 0, count: right.count + 1), count: left.count + 1)
        for row in 0...left.count { distance[row][0] = row * 2 }
        for column in 0...right.count { distance[0][column] = column * 2 }
        if !left.isEmpty && !right.isEmpty {
            for row in 1...left.count {
                for column in 1...right.count {
                    let cost = cost(of: kind(left[row - 1], right[column - 1]))
                    distance[row][column] = min(
                        distance[row - 1][column] + 2, distance[row][column - 1] + 2,
                        distance[row - 1][column - 1] + cost)
                }
            }
        }

        var parts: [Part] = []
        var row = left.count
        var column = right.count
        while row > 0 || column > 0 {
            if row > 0 && column > 0 {
                let difference = kind(left[row - 1], right[column - 1])
                if distance[row][column] == distance[row - 1][column - 1] + cost(of: difference) {
                    parts.append(Part(kind: difference, expected: left[row - 1], response: right[column - 1]))
                    row -= 1
                    column -= 1
                    continue
                }
            }
            if row > 0 && distance[row][column] == distance[row - 1][column] + 2 {
                parts.append(Part(kind: .difference, expected: left[row - 1], response: ""))
                row -= 1
            } else {
                parts.append(Part(kind: .difference, expected: "", response: right[column - 1]))
                column -= 1
            }
        }
        return parts.reversed()
    }

    private static func cost(of kind: Kind) -> Int {
        switch kind {
        case .match: 0
        case .softDifference: 1
        case .difference: 2
        }
    }

    private static func kind(_ expected: String, _ response: String) -> Kind {
        if expected.precomposedStringWithCanonicalMapping == response.precomposedStringWithCanonicalMapping {
            return .match
        }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let locale = Locale(identifier: "en_US_POSIX")
        if expected.folding(options: options, locale: locale) == response.folding(options: options, locale: locale) {
            return .softDifference
        }
        return .difference
    }
}

import Foundation
import Testing

@testable import LexcalliCore

struct ExerciseEventTests {
    @Test func writingEventKeepsRawResponseAndSnapshots() throws {
        // Given a Writing response with spaces and a missing accent
        let note = Note(term: "λέξη", meaning: "word")
        let prompt = try #require(WritingExercise().prompt(for: note))
        let attempt = try #require(ExerciseAttempt(prompt: .writing(prompt), response: .writing("  λεξη ")))

        // When
        let event = ExerciseEvent(
            sessionID: UUID(), answeredAt: Date(timeIntervalSince1970: 123.4567), attempt: attempt)

        // Then
        #expect(event.attempt == .writing(prompt: prompt, response: "  λεξη "))
        #expect(event.attempt.cardID.direction == .reverse)
        #expect(event.answeredAt == Date(milliseconds: 123_457))
        #expect(event.version == 1)
        #expect(event.grade == .hard)
        #expect(event.schedulingObservation?.cardID == prompt.cardID)
        #expect(event.schedulingObservation?.position.answeredAt == Date(milliseconds: 123_457))
    }

    @Test(arguments: [
        ("καλό βράδυ", "καλό βράδυ ", ExerciseGrade.good),
        ("Τα λέμε!", "τα \t λέμε ", .good),
        ("πώς;", "πω\u{301}ς;", .good),
        ("Haus", "haus", .good),
        ("σπουδάζω", "σπουδαζω", .hard),
        ("ωραία", "ωραια", .hard),
        ("έτσι κι έτσι", "έτσι και έτσι", .hard),
        ("το τηλέφωνο", "το τιλέφονο", .hard),
        ("το μουσείο", "το μουσιο", .hard),
        ("καληνύχτα", "Κάλι νιχτα", .again),
        ("μελετάω", "μαθαίνω ", .again),
        ("το ράφι", "το ", .again),
        ("24/7", "24/7", .good),
        ("Καλώς ήρθες/ήρθατε", "Καλώς ήρθες", .again),
    ])
    func writingGradesNormalizedText(_ expected: String, _ response: String, _ grade: ExerciseGrade) {
        // When
        let actual = WritingExercise().grade(expected: expected, response: response)

        // Then
        #expect(actual == grade)
    }

    /// The limit is one typo, or one per five letters of the expected answer. A slash term allows none.
    @Test(arguments: [
        ("ja", "na", ExerciseGrade.hard),
        ("butterfly", "buterfly", .hard),
        ("butterfly", "buterfli", .again),
        ("strawberry", "strawbary", .hard),
        ("strawberry", "strawbari", .again),
        ("24/7", "24/6", .again),
    ])
    func writingTypoLimitBoundaries(_ expected: String, _ response: String, _ grade: ExerciseGrade) {
        // When
        let actual = WritingExercise().grade(expected: expected, response: response)

        // Then
        #expect(actual == grade)
    }

    // Byte-level retry identity is a storage concern: see `ExerciseEventPayloadTests`.

    @Test func rejectsBlankWritingAndForeignSelection() throws {
        // Given a Writing prompt and a Pick-one prompt with two options
        let note = Note(term: "word", meaning: "meaning")
        let other = Note(term: "other", meaning: "second")
        let writing = try #require(WritingExercise().prompt(for: note))
        let choice = try #require(PickOneExercise(optionCount: 2))
        var random = SystemRandomNumberGenerator()
        let card = Card.ID(noteID: note.id, direction: .forward)
        let prompt = try #require(choice.prompt(for: card, in: [note, other], using: &random))

        // When
        let blank = ExerciseAttempt(prompt: .writing(writing), response: .writing("  "))
        let foreign = ExerciseAttempt(prompt: .pickOne(prompt), response: .pickOne(UUID()))
        let correct = ExerciseAttempt(prompt: .pickOne(prompt), response: .pickOne(note.id))
        let wrong = ExerciseAttempt(prompt: .pickOne(prompt), response: .pickOne(other.id))

        // Then
        #expect(blank == nil)
        #expect(foreign == nil)
        #expect(correct?.grade == .good)
        #expect(wrong?.grade == .again)
    }
}

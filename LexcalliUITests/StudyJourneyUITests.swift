import XCTest

/// One seeded library walked end to end: flashcard study, the Mixed unlock, settings, and a cold relaunch that must
/// keep review history and due dates.
@MainActor
final class StudyJourneyUITests: XCTestCase {
    private let library = "UITest-\(UUID().uuidString)"
    private let germanID = "5A3B6C1E-0D2F-4E11-9C1A-000000000001"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testFlashcardStudyUnlocksMixedAndSurvivesRelaunch() {
        var app = launch()
        XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 10))
        let germanFlashcards = app.buttons["practice.flashcards.\(germanID)"]
        let germanMixed = app.buttons["practice.mixed.\(germanID)"]
        XCTAssertTrue(germanFlashcards.waitForExistence(timeout: 10))
        XCTAssertTrue(germanFlashcards.isEnabled)
        XCTAssertFalse(germanMixed.isEnabled)
        XCTAssertTrue(app.staticTexts["Complete a flashcard review to unlock Exercises."].firstMatch.exists)
        attachScreenshot("Practice before first review", app)

        // This deck has no recorded audio, so the speaker uses the system read-aloud voice; pressing it never flips.
        tap(containing: "Japanese Nature", in: app)
        let speaker = app.buttons["Speak"].firstMatch
        XCTAssertTrue(speaker.waitForExistence(timeout: 10))
        XCTAssertTrue(speaker.isHittable)
        XCTAssertGreaterThanOrEqual(speaker.frame.width.rounded(), 44)
        XCTAssertEqual(speaker.frame.width, speaker.frame.height, accuracy: 1)
        speaker.press(forDuration: 2)
        XCTAssertFalse(app.buttons["Good"].exists)

        // Answering the last card ends the session.
        for position in 1...3 {
            XCTAssertTrue(app.staticTexts["\(position) of 3"].waitForExistence(timeout: 10))
            app.buttons["Show Answer"].tap()
            app.buttons["Good"].tap()
        }
        XCTAssertTrue(app.staticTexts["Session Complete"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["3 of 6 cards studied"].waitForExistence(timeout: 10))

        // Notes are due together; one card per note, in a fixed order, the answer hidden until revealed.
        germanFlashcards.tap()
        XCTAssertTrue(app.staticTexts["1 of 4"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Good"].exists)
        XCTAssertFalse(app.staticTexts["butterfly"].exists)
        app.buttons["Show Answer"].tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Again"].exists)
        XCTAssertTrue(app.buttons["Hard"].exists)
        XCTAssertFalse(app.buttons["Easy"].exists)
        attachScreenshot("Revealed card", app)
        app.buttons["Good"].tap()

        // Anywhere on the card flips it, here the blank band near its top, and only the shown side is accessible.
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 10))
        let card = app.descendants(matching: .any)["flashCard"]
        XCTAssertTrue(card.label.contains("die Blume"), card.label)
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["Good"].waitForExistence(timeout: 5))
        XCTAssertFalse(card.label.contains("die Blume"), card.label)
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["3 of 4"].waitForExistence(timeout: 10))

        // Finish leaves at once, and the saved review unlocks Mixed.
        app.navigationBars.buttons["Finish"].tap()
        XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 10))
        let unlocked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: germanMixed)
        wait(for: [unlocked], timeout: 10)

        let before = statuses(of: "der Schmetterling", in: app)
        XCTAssertTrue(before.forward.contains("1 review"), before.forward)
        XCTAssertTrue(before.reverse.contains("0 reviews"), before.reverse)

        // A real process termination, then a cold launch on the same library.
        app.terminate()
        app = launch()
        XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 10))
        let mixed = app.buttons["practice.mixed.\(germanID)"]
        XCTAssertTrue(mixed.waitForExistence(timeout: 10))
        XCTAssertTrue(mixed.isEnabled)
        mixed.tap()
        XCTAssertTrue(app.staticTexts["1 of 4"].waitForExistence(timeout: 10))
        app.navigationBars.buttons["Finish"].tap()
        XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 10))

        show("Settings", in: app)
        for page in ["Cards", "Appearance", "About"] {
            let row = app.buttons[page]
            XCTAssertTrue(row.waitForExistence(timeout: 10), "No Settings row \(page)")
            row.tap()
            XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: 5), "\(page) page didn't open")
            app.navigationBars[page].buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }

        let after = statuses(of: "der Schmetterling", in: app)
        XCTAssertEqual(after.forward, before.forward)
        XCTAssertEqual(after.reverse, before.reverse)
    }

    func testCreatesRenamesAndReopensMix() {
        var app = launch()
        let create = app.buttons["Create Mix"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        let toolbarCreate = app.navigationBars["Practice"].buttons["practice.createMix"]
        XCTAssertFalse(toolbarCreate.exists)
        create.tap()
        let name = app.textFields["Mix name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Travel")
        let members = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mix.member."))
        XCTAssertTrue(members.element(boundBy: 1).waitForExistence(timeout: 5))
        for index in 0..<2 {
            let member = members.element(boundBy: index)
            member.switches.firstMatch.tap()
            XCTAssertEqual(member.value as? String, "1")
        }
        let save = app.navigationBars.buttons["Save"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let edit = app.buttons["Edit Travel"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        let deckCount = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 decks")).firstMatch
        XCTAssertTrue(deckCount.exists)
        XCTAssertTrue(toolbarCreate.waitForExistence(timeout: 5))
        toolbarCreate.tap()
        let cancel = app.navigationBars["Create Mix"].buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))

        archiveDeck("Japanese Nature", in: app)
        show("Practice", in: app)
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(members.count, 1)
        XCTAssertTrue(app.staticTexts["Archived decks stay in this Mix."].exists)
        XCTAssertFalse(save.isEnabled)
        name.tap()
        name.typeText(" Words")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.buttons["Exercises — Travel Words"].waitForExistence(timeout: 5))
        XCTAssertTrue(deckCount.exists)

        app.terminate()
        app = launch()
        let exercises = app.buttons["Exercises — Travel Words"]
        XCTAssertTrue(exercises.waitForExistence(timeout: 10))
        exercises.tap()
        XCTAssertTrue(app.staticTexts["Nothing Due"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 5))
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = ["LEXCALLI_LIBRARY": library, "LEXCALLI_SEED_SAMPLES": "1"]
        app.launch()
        return app
    }

    private func show(_ section: String, in app: XCUIApplication) {
        let menu = app.buttons["Menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let row = app.buttons[section]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
    }

    private func archiveDeck(_ name: String, in app: XCUIApplication) {
        show("Decks", in: app)
        let deck = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(deck.waitForExistence(timeout: 5))
        deck.press(forDuration: 1)
        let archive = app.buttons["Archive"]
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        XCTAssertTrue(app.buttons["decks.archived"].waitForExistence(timeout: 5))
    }

    private func tap(containing label: String, in app: XCUIApplication) {
        let button = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No button containing \(label)")
        button.tap()
    }

    private func statuses(of word: String, in app: XCUIApplication) -> (forward: String, reverse: String) {
        show("Decks", in: app)
        tap(containing: "German Basics", in: app)
        tap(containing: word, in: app)
        let forward = app.descendants(matching: .any)["cardStatus.forward"]
        let reverse = app.descendants(matching: .any)["cardStatus.reverse"]
        XCTAssertTrue(forward.waitForExistence(timeout: 10))
        XCTAssertTrue(reverse.waitForExistence(timeout: 10))
        return (forward.label, reverse.label)
    }

    private func attachScreenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        add(attachment)
    }
}

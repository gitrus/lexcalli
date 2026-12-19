import XCTest

/// One journey per exercise kind. Each runs on a fixture deck whose first exercise is that kind; `failOnce` loses the
/// first saved acknowledgement so the retry path is part of the happy path.
@MainActor
final class MixedExerciseUITests: XCTestCase {
    private let library = "UITest-Mixed-\(UUID().uuidString)"
    private let fixtureID = "6A3B6C1E-0D2F-4E11-9C1A-000000000001"

    override func setUp() async throws { continueAfterFailure = false }

    func testWritingRetryRetainsFinalFeedbackAndSurvivesRelaunch() {
        var app = launch(fixture: "writing", failOnce: true)
        startMixed(app)
        let field = app.descendants(matching: .any)["writing.response"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Greek"].exists)
        XCTAssertFalse(app.staticTexts["Expected"].exists)
        XCTAssertFalse(app.staticTexts["πώς σε λένε;"].exists)
        XCTAssertFalse(app.buttons["Show Answer"].exists)
        XCTAssertFalse(app.buttons["Check Answer"].isEnabled)
        field.tap()
        field.typeText("  wrong answer ")
        // Keyboard submission uses exactly the same confirmation path as the button.
        field.typeText("\n")
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(field.isEnabled)
        XCTAssertEqual(field.value as? String, "  wrong answer ")
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertFalse(app.staticTexts["Expected"].exists)

        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.staticTexts["Expected"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Actual"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["writing.actual"].firstMatch.label, "wrong answer")
        XCTAssertTrue(app.descendants(matching: .any)["writing.expected"].firstMatch.exists)
        XCTAssertEqual(field.value as? String, "  wrong answer ")
        XCTAssertTrue(app.staticTexts["1 of 1"].exists)
        screenshot("Writing feedback after lost acknowledgement", app)
        let differences = app.descendants(matching: .any)["writing.differences"].firstMatch
        app.buttons["writing.comparisonInfo"].tap()
        XCTAssertTrue(differences.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(differences.label.contains("Different text"), differences.label)
        closeComparisonInfo(app)

        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Exercises completed: 1"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Flashcards reviewed: 0"].exists, app.debugDescription)
        app.buttons["Done"].tap()
        app.terminate()
        app = launch(fixture: "writing")
        startMixed(app)
        // Exercise-only work remains due, and saved history still unlocks Mixed.
        XCTAssertTrue(app.staticTexts["1 of 1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["writing.response"].exists)
        XCTAssertFalse(app.staticTexts["Expected"].exists)
    }

    func testWritingAtAccessibilitySizeKeepsConfirmationReachable() {
        let app = launch(fixture: "writingLatin", largeText: true)
        startMixed(app)
        let field = app.descendants(matching: .any)["writing.response"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("a long phrase with several words and punctuation;")
        let check = app.buttons["Check Answer"]
        XCTAssertTrue(check.isHittable)
        check.tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        let info = app.buttons["writing.comparisonInfo"]
        reveal(info, in: app)
        screenshot("Writing at accessibility size", app)
        info.tap()
        let differences = app.descendants(matching: .any)["writing.differences"].firstMatch
        XCTAssertTrue(differences.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(differences.label.contains("Case or accent difference"), differences.label)
        XCTAssertTrue(differences.label.contains("LATIN CAPITAL LETTER A"), differences.label)
        closeComparisonInfo(app)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
    }

    func testPickOneSelectionStaysPrivateAndRetryShowsWrongAnswerFeedback() {
        let app = launch(fixture: "pickOne", failOnce: true)
        startMixed(app)
        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pick.option."))
        XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(options.count, 4)
        XCTAssertTrue(app.staticTexts["Pick from 4"].exists)
        XCTAssertFalse(app.buttons["Check Answer"].isEnabled)
        assertNoPickOneAudio(app)
        screenshot("Pick-one neutral options", app)

        // Selecting reveals nothing, and a new selection replaces the old one.
        app.buttons["house"].tap()
        XCTAssertEqual(app.buttons["house"].value as? String, "Selected")
        app.buttons["tree"].tap()
        XCTAssertEqual(app.buttons["tree"].value as? String, "Selected")
        XCTAssertEqual(app.buttons["house"].value as? String ?? "", "")
        assertNoPickOneAudio(app)

        app.buttons["Check Answer"].tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons["tree"].value as? String, "Selected")
        XCTAssertFalse((app.buttons["house"].value as? String ?? "").contains("Correct answer"))
        assertNoPickOneAudio(app)

        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["tree"].value as? String, "Your selection. Not the expected answer")
        XCTAssertEqual(app.buttons["house"].value as? String, "Correct answer")
        for option in options.allElementsBoundByIndex { XCTAssertFalse(option.isEnabled) }
        assertLearnedWordAudio(app, identifier: "pick.questionAudio", label: "Listen to question: Haus")
        screenshot("Pick-one wrong answer after retry", app)

        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Check Answer"].isEnabled)
        assertNoPickOneAudio(app)
        for option in options.allElementsBoundByIndex { XCTAssertEqual(option.value as? String ?? "", "") }
    }

    func testPickOneReverseAtAccessibilitySizeScrollsAnswerAudioIntoView() {
        let app = launch(fixture: "pickOneReverse", largeText: true)
        startMixed(app)
        let answer = app.buttons["Haus"]
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["house"].exists)
        assertNoPickOneAudio(app)
        reveal(answer, in: app)
        answer.tap()
        XCTAssertTrue(app.buttons["Check Answer"].isHittable)
        app.buttons["Check Answer"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 10))
        // No swipe after confirmation: the app must bring the learned word's speaker into view itself.
        let audio = app.buttons["pick.correctAudio"]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: audio)],
            timeout: 10)
        assertLearnedWordAudio(app, identifier: "pick.correctAudio", label: "Listen to correct answer: Haus")
        XCTAssertEqual(answer.value as? String, "Your selection. Correct answer")
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        screenshot("Pick-one reverse feedback at accessibility size", app)
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 10))
    }

    func testMatchPairsPairingIsPrivateUntilSavedAndRetryKeepsIt() {
        let app = launch(fixture: "matchPairs", failOnce: true)
        startMixed(app)
        XCTAssertTrue(app.staticTexts["Match 4 pairs"].waitForExistence(timeout: 10), app.debugDescription)
        let lefts = matchItems(app, side: "left")
        XCTAssertEqual(lefts.count, 4)
        XCTAssertEqual(matchItems(app, side: "right").count, 4)
        XCTAssertFalse(app.buttons["Check Answer"].isEnabled)
        let ids = lefts.allElementsBoundByIndex.map { $0.identifier.replacingOccurrences(of: "match.left.", with: "") }
        let left = { (id: String) in app.buttons["match.left.\(id)"] }
        let right = { (id: String) in app.buttons["match.right.\(id)"] }
        XCTAssertEqual(left(ids[0]).value as? String, "Not paired")

        // Two crossed pairs, made from either side, and two right ones.
        left(ids[0]).tap()
        XCTAssertEqual(left(ids[0]).value as? String, "Selected")
        right(ids[1]).tap()
        XCTAssertEqual(left(ids[0]).value as? String, "Pair 1, with \(right(ids[1]).label)")
        right(ids[0]).tap()
        left(ids[1]).tap()
        left(ids[2]).tap()
        right(ids[2]).tap()
        // A paired item breaks its pair when tapped, and pairs again from the other column.
        left(ids[2]).tap()
        XCTAssertEqual(right(ids[2]).value as? String, "Not paired")
        right(ids[2]).tap()
        left(ids[3]).tap()
        right(ids[3]).tap()
        XCTAssertTrue(app.buttons["Check Answer"].isEnabled)
        XCTAssertFalse((left(ids[0]).value as? String ?? "").contains("Correct"))
        screenshot("Match pairs before checking", app)

        app.buttons["Check Answer"].tap()
        XCTAssertTrue(app.buttons["Try Again"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["2 of 4 pairs correct"].exists)
        XCTAssertFalse(left(ids[0]).isEnabled)
        XCTAssertTrue((left(ids[0]).value as? String ?? "").hasPrefix("Pair "))

        app.buttons["Try Again"].tap()
        XCTAssertTrue(app.staticTexts["2 of 4 pairs correct"].waitForExistence(timeout: 10), app.debugDescription)
        let results = app.descendants(matching: .any)
        XCTAssertEqual(results.matching(NSPredicate(format: "value == %@", "Correct pair")).count, 2)
        XCTAssertEqual(results.matching(NSPredicate(format: "value BEGINSWITH %@", "Not a pair. Correct: ")).count, 2)
        for id in ids {
            let audio = results["match.result.\(id)"].firstMatch.buttons.firstMatch
            XCTAssertTrue(audio.exists, "Missing speaker for \(id)")
            XCTAssertGreaterThanOrEqual(audio.frame.width.rounded(), 44)
        }
        screenshot("Match pairs result", app)
        app.buttons["Continue"].tap()
        XCTAssertTrue(app.staticTexts["2 of 4"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Check Answer"].isEnabled)
    }

    func testMatchPairsAtAccessibilitySizeStacksColumnsAndKeepsActionsReachable() {
        let app = launch(fixture: "matchPairs", largeText: true)
        startMixed(app)
        let lefts = matchItems(app, side: "left")
        XCTAssertTrue(lefts.firstMatch.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(matchItems(app, side: "right").firstMatch.frame.minY, lefts.firstMatch.frame.maxY)
        let ids = lefts.allElementsBoundByIndex.map { $0.identifier.replacingOccurrences(of: "match.left.", with: "") }
        for id in ids {
            for item in [app.buttons["match.left.\(id)"], app.buttons["match.right.\(id)"]] {
                reveal(item, in: app)
                item.tap()
            }
        }
        let check = app.buttons["Check Answer"]
        XCTAssertTrue(check.isHittable)
        screenshot("Match pairs stacked at accessibility size", app)
        check.tap()
        let heading = app.staticTexts["4 of 4 pairs correct"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: heading)],
            timeout: 10)
        XCTAssertTrue(app.buttons["Continue"].isHittable)
        screenshot("Match pairs result at accessibility size", app)
    }

    func testInsufficientChoicesUseFlashcardFallback() {
        let app = launch(fixture: "smallDeck")
        startMixed(app)
        XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Check Answer"].exists)
        app.buttons["Show Answer"].tap()
        app.buttons["Good"].tap()
        XCTAssertTrue(app.staticTexts["Session Complete"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Flashcards reviewed: 1"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exercises completed: 0"].exists, app.debugDescription)
    }

    private func assertNoPickOneAudio(_ app: XCUIApplication) {
        XCTAssertFalse(app.buttons["pick.correctAudio"].exists)
        XCTAssertFalse(app.buttons["pick.questionAudio"].exists)
    }

    /// Exactly one speaker, for the learned word, reachable and playable without leaving the feedback.
    private func assertLearnedWordAudio(_ app: XCUIApplication, identifier: String, label: String) {
        let audio = app.buttons[identifier]
        XCTAssertTrue(audio.waitForExistence(timeout: 10))
        let speakers = NSPredicate(format: "identifier IN %@", ["pick.questionAudio", "pick.correctAudio"])
        XCTAssertEqual(app.buttons.matching(speakers).count, 1)
        XCTAssertEqual(audio.label, label)
        XCTAssertTrue(audio.isHittable)
        XCTAssertGreaterThanOrEqual(audio.frame.width.rounded(), 44)
        XCTAssertGreaterThanOrEqual(audio.frame.height.rounded(), 44)
        audio.tap()
        XCTAssertTrue(app.buttons["Continue"].exists)
    }

    private func matchItems(_ app: XCUIApplication, side: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "match.\(side)."))
    }

    /// Scrolls toward the element in held drags until it is hittable. A swipe flings to either end, and a row in the
    /// middle of the stacked columns is off screen at both. Each drag moves 40% of the visible height, under one screen
    /// so nothing is skipped; enough drags cross the writing feedback at accessibility size, four screens tall.
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let scrollView = app.scrollViews.firstMatch
        let center = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<16 where !element.isHittable {
            let towardBottom = element.frame.midY > scrollView.frame.midY
            let target = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: towardBottom ? 0.1 : 0.9))
            center.press(forDuration: 0.05, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }

    private func closeComparisonInfo(_ app: XCUIApplication) {
        let close = app.buttons["writing.comparisonInfo.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
    }

    private func launch(fixture: String, failOnce: Bool = false, largeText: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "LEXCALLI_LIBRARY": library, "LEXCALLI_SEED_SAMPLES": "1", "LEXCALLI_EXERCISE_FIXTURE": fixture,
        ]
        if failOnce { app.launchEnvironment["LEXCALLI_FAIL_EXERCISE_ACK_ONCE"] = "1" }
        if largeText {
            app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        return app
    }

    private func startMixed(_ app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Menu"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Decks"].waitForExistence(timeout: 10))
        let mixed = app.buttons["practice.mixed.\(fixtureID)"]
        for _ in 0..<4 where !mixed.isHittable { app.swipeUp() }
        XCTAssertTrue(mixed.isHittable, mixed.debugDescription)
        mixed.tap()
    }

    private func screenshot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        add(attachment)
    }
}

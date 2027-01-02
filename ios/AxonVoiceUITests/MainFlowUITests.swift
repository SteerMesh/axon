import XCTest

/// The main voice flow against the mock Mesh host (`MockMeshProtocol`, enabled by the
/// `-ui-testing` launch argument): idle quick actions, listening with a live transcript,
/// thinking, the spoken reply with its caption and action cards, and a confirm sheet.
final class MainFlowUITests: XCTestCase {
    @MainActor private lazy var app: XCUIApplication = {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing"]
        return app
    }()

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testVoiceTurnShowsCaptionAndCards() {
        app.launch()

        // Idle: the default quick actions, no text field on the main screen.
        XCTAssertTrue(app.buttons["action-quick-next"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["action-quick-reminders"].exists)
        XCTAssertTrue(app.buttons["action-quick-mesh"].exists)
        XCTAssertTrue(app.buttons["action-quick-plan"].exists)
        XCTAssertEqual(app.textFields.count, 0)
        screenshot("1-idle")

        // Tap the mic once: listening with a live transcript.
        let mic = app.buttons["mic"]
        XCTAssertTrue(mic.exists)
        mic.tap()
        let transcript = app.staticTexts["liveTranscript"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 5))
        let full = NSPredicate(format: "label == %@", "What's on my plate this afternoon?")
        expectation(for: full, evaluatedWith: transcript)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["action-quick-next"].exists, "cards hide while listening")
        screenshot("2-listening")

        // Tap again to send: thinking, then the reply.
        mic.tap()
        // The mock answers in about a second, so the thinking state may already be gone.
        if app.descendants(matching: .any)["thinking"].waitForExistence(timeout: 1) {
            screenshot("3-thinking")
        }

        let say = app.staticTexts["say"]
        XCTAssertTrue(say.waitForExistence(timeout: 10))
        XCTAssertTrue(say.label.hasPrefix("You have the DRIFT review at three"))
        XCTAssertTrue(app.staticTexts["show"].exists)
        XCTAssertTrue(app.buttons["action-remind-invoice"].exists)
        XCTAssertTrue(app.buttons["action-open-201"].exists)
        XCTAssertTrue(app.buttons["action-draft-ana"].exists)
        XCTAssertTrue(app.buttons["action-more"].exists)
        XCTAssertFalse(app.buttons["action-quick-next"].exists)
        screenshot("4-reply-with-cards")

        // A reminder card asks for confirmation; cancelling writes nothing.
        app.buttons["action-remind-invoice"].tap()
        XCTAssertTrue(app.navigationBars["Add reminder?"].waitForExistence(timeout: 3))
        screenshot("5-confirm-reminder")
        app.navigationBars["Add reminder?"].buttons["Cancel"].tap()
        XCTAssertTrue(say.waitForExistence(timeout: 3))
    }

    @MainActor
    func testQuickActionSendsAFollowUp() {
        app.launch()
        let quick = app.buttons["action-quick-plan"]
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        quick.tap()
        XCTAssertTrue(app.staticTexts["say"].waitForExistence(timeout: 10))
        // A reply card sends the next turn without typing.
        app.buttons["action-more"].tap()
        XCTAssertTrue(app.staticTexts["What about tomorrow?"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["say"].waitForExistence(timeout: 10))
    }

    /// Cards after the first share two equal columns, also when one sits alone in a row.
    @MainActor
    func testCardsAfterTheFirstTakeHalfTheRow() {
        app.launchArguments.append("-mock-two-actions")
        app.launch()
        let quick = app.buttons["action-quick-plan"]
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        // Idle: three quick cards after the first, so the last one is alone on its row.
        let first = app.buttons["action-quick-next"]
        assertHalfWidth(app.buttons["action-quick-reminders"], of: first)
        assertHalfWidth(app.buttons["action-quick-mesh"], of: first, column: 2)
        assertHalfWidth(app.buttons["action-quick-plan"], of: first)
        screenshot("8-idle-grid")

        quick.tap()
        let lone = app.buttons["action-more"]
        XCTAssertTrue(lone.waitForExistence(timeout: 10))
        assertHalfWidth(lone, of: app.buttons["action-remind-invoice"])
        screenshot("9-two-actions")
    }

    @MainActor private func assertHalfWidth(_ card: XCUIElement, of fullWidth: XCUIElement, column: Int = 1,
                                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(card.exists, file: file, line: line)
        let expected = (fullWidth.frame.width - 12) / 2   // 12pt column spacing
        XCTAssertEqual(card.frame.width, expected, accuracy: 2,
                       "card \(card.identifier) should take half the row", file: file, line: line)
        let left = column == 1 ? fullWidth.frame.minX : fullWidth.frame.maxX - expected
        XCTAssertEqual(card.frame.minX, left, accuracy: 2, file: file, line: line)
    }

    @MainActor
    func testUnreachableHostShowsOfflineState() {
        app.launchArguments.append("-mock-unreachable")
        app.launch()
        let quick = app.buttons["action-quick-next"]
        XCTAssertTrue(quick.waitForExistence(timeout: 5))
        quick.tap()
        let notice = app.descendants(matching: .any)["notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Can't reach Mesh"))
        XCTAssertTrue(app.buttons["action-retry"].exists)
        screenshot("6-unreachable")
    }

    @MainActor
    func testWidgetLinkWaitsForATap() {
        app.launch()
        XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 5))
        app.open(URL(string: "axonvoice://listen")!)
        XCTAssertTrue(app.staticTexts["tapToTalk"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["liveTranscript"].exists, "a link must not start the mic")
        screenshot("7-tap-to-talk")
    }
}

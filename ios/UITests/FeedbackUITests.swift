import XCTest

/// Settings ▸ Feedback against the fake server's three items (`FakeFeedback`, `-QuickrUITest`):
/// the list, a screenshot item's detail and its status change, a crash's log; with light and dark
/// screenshots of the list and the detail (feedback.md §12.3).
final class FeedbackUITests: XCTestCase {
    static let screenshotId = "00000000-0000-4000-8000-0000000000c1"
    static let crashId = "00000000-0000-4000-8000-0000000000c2"

    override func setUp() { continueAfterFailure = false }
    /// The appearance before this class ran, put back after it (each test sets its own).
    nonisolated(unsafe) private static var previousAppearance: XCUIDevice.Appearance = .unspecified
    override class func setUp() { previousAppearance = XCUIDevice.shared.appearance }
    override class func tearDown() { XCUIDevice.shared.appearance = previousAppearance }

    @MainActor
    func testListDetailAndStatusChange() {
        XCUIDevice.shared.appearance = .light
        let app = launch()
        openFeedback(app)
        let row = element(app, "feedback.row.\(Self.screenshotId)")
        XCTAssertTrue(row.label.contains("The timer skips a lap when the screen locks."), row.label)
        XCTAssertTrue(row.label.contains("New"), row.label)
        XCTAssertTrue(element(app, "feedback.row.\(Self.crashId)").exists)
        snap(app, "feedback-list-light")

        row.tap()
        XCTAssertTrue(element(app, "feedback.comment").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "feedback.screenshot.0").waitForExistence(timeout: 10))
        snap(app, "feedback-detail-light")
        let missing = element(app, "feedback.screenshot.1.unavailable")
        for _ in 0..<6 where !missing.exists { app.swipeUp() }
        XCTAssertTrue(missing.exists, "the missing image says why")
        for _ in 0..<6 where !app.buttons["feedback.status"].isHittable { app.swipeDown() }

        // One PATCH {status}; the list follows.
        let status = app.buttons["feedback.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.tap()
        let triaged = app.buttons["Triaged"]
        XCTAssertTrue(triaged.waitForExistence(timeout: 5))
        triaged.tap()
        XCTAssertTrue(wait(for: status, contains: "Triaged"), status.label)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(wait(for: row, contains: "Triaged"), row.label)

        // The crash: its log, collapsed until opened.
        element(app, "feedback.row.\(Self.crashId)").tap()
        let log = element(app, "feedback.crashLog")
        XCTAssertTrue(log.waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "feedback.crashLog.text").exists)
        log.tap()
        XCTAssertTrue(element(app, "feedback.crashLog.text").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "feedback.issue").exists, "the issue link, read-only")
        snap(app, "feedback-crash-light")
    }

    @MainActor
    func testDarkShots() {
        XCUIDevice.shared.appearance = .dark
        let app = launch()
        openFeedback(app)
        snap(app, "feedback-list-dark")
        element(app, "feedback.row.\(Self.screenshotId)").tap()
        XCTAssertTrue(element(app, "feedback.screenshot.0").waitForExistence(timeout: 10))
        snap(app, "feedback-detail-dark")
    }

    // MARK: - Helpers

    @MainActor
    private func openFeedback(_ app: XCUIApplication) {
        // Lists build rows lazily: scroll until the row is there.
        XCTAssertTrue(element(app, "settings.serverURL").waitForExistence(timeout: 15))
        let link = element(app, "settings.feedback")
        for _ in 0..<12 where !(link.exists && link.isHittable) { app.swipeUp() }
        XCTAssertTrue(link.isHittable, "Settings ▸ TestFlight ▸ Feedback")
        link.tap()
        XCTAssertTrue(element(app, "feedback.row.\(Self.screenshotId)").waitForExistence(timeout: 15))
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(for element: XCUIElement, contains text: String, timeout: TimeInterval = 10) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrOpen", "quickr://settings",
        ]
        app.launch()
        return app
    }
}

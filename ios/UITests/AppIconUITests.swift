import XCTest

/// Settings ▸ Appearance ▸ App icon (themes.md §4.4, §6.1, §7.3 IU), against the fake server
/// (`-QuickrUITest`). iOS confirms every change with its own alert, accepted by its only button
/// (locale-independent: `buttons.firstMatch`). The selection follows `alternateIconName`, so the
/// assertions observe what iOS did. Light and dark, each ending on the default icon.
final class AppIconUITests: XCTestCase {
    @MainActor private var springboard: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    override func setUp() { continueAfterFailure = false }
    /// The appearance before this class ran, put back after it (each test sets its own).
    nonisolated(unsafe) private static var previousAppearance: XCUIDevice.Appearance = .unspecified
    override class func setUp() { previousAppearance = XCUIDevice.shared.appearance }
    override class func tearDown() { XCUIDevice.shared.appearance = previousAppearance }

    @MainActor func testChoosingAnIconAndBackLight() throws { try run(.light, "light") }
    @MainActor func testChoosingAnIconAndBackDark() throws { try run(.dark, "dark") }

    @MainActor
    private func run(_ appearance: XCUIDevice.Appearance, _ mode: String) throws {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        app.launchArguments = ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrOpen", "quickr://settings"]
        app.launch()
        let row = element(app, "settings.appIcon")
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the App icon row (alternate icons are supported)")
        row.tap()

        let tally = element(app, "appIcon.tally")
        let ring = element(app, "appIcon.ring")
        XCTAssertTrue(tally.waitForExistence(timeout: 5))
        // A previous run that stopped midway can leave an alternate: start from the default.
        if !tally.isSelected { choose(tally, in: app) }
        XCTAssertTrue(tally.isSelected, "starts on the default")
        XCTAssertFalse(ring.isSelected)
        snap(app.screenshot(), "appicon-\(mode)-1-picker-default")
        try assertAccessible(app)

        choose(ring, in: app)
        XCTAssertTrue(ring.isSelected, "the alternate is selected")
        XCTAssertFalse(tally.isSelected)
        snap(app.screenshot(), "appicon-\(mode)-2-picker-ring")

        XCUIDevice.shared.press(.home)
        sleep(2)
        snap(XCUIScreen.main.screenshot(), "appicon-\(mode)-3-home-ring")
        app.activate()
        XCTAssertTrue(ring.waitForExistence(timeout: 10))

        choose(tally, in: app)
        XCTAssertTrue(tally.isSelected, "back on the default")
        XCTAssertFalse(ring.isSelected)
        app.navigationBars["App icon"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(wait(for: row, value: "Tally"), "Settings shows the default")
    }

    /// Taps `card`, accepts iOS's alert, and waits until the card is selected (its `.isSelected` trait).
    @MainActor
    private func choose(_ card: XCUIElement, in app: XCUIApplication) {
        card.tap()
        // iOS's "You have changed the icon" alert: UIKit presents it over the app's own window
        // (SpringBoard on some versions), so look in both.
        let inApp = app.alerts.firstMatch
        let onSpringboard = springboard.alerts.firstMatch
        let shown = XCTWaiter.wait(
            for: [
                XCTNSPredicateExpectation(
                    predicate: NSPredicate { _, _ in inApp.exists || onSpringboard.exists }, object: nil)
            ], timeout: 10)
        XCTAssertEqual(shown, .completed, "iOS confirms the change")
        (inApp.exists ? inApp : onSpringboard).buttons.firstMatch.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed, "\(card.identifier) is selected")
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(for element: XCUIElement, value: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func snap(_ shot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

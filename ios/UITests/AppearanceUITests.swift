import XCTest

/// Settings ▸ Appearance ▸ Theme (themes.md §6.1, §7.3 TU), against the fake server
/// (`-QuickrUITest`). UI tests keep the theme in the app's own suite, cleared at each launch unless
/// `-QuickrKeepTheme` (ThemeLaunch), so no other test sees a theme this one picked.
final class AppearanceUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Picking Pine applies it at once without leaving the picker, shows in Settings, and survives a
    /// relaunch.
    @MainActor
    func testPickingAThemeAppliesInPlaceAndPersists() throws {
        let themes = try Self.themes()
        let app = launch()
        let row = element(app, "settings.theme")
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        XCTAssertEqual(row.value as? String, themes.defaultName, "a fresh launch is on the default")
        row.tap()

        let pine = element(app, "theme.pine")
        XCTAssertTrue(pine.waitForExistence(timeout: 5))
        let current = element(app, "theme.\(themes.defaultID)")
        XCTAssertEqual(current.value as? String, "Selected")
        XCTAssertNotEqual(pine.value as? String, "Selected")
        snap(app, "appearance-1-picker-default")

        pine.tap()
        XCTAssertTrue(wait(for: pine, value: "Selected"), "the tapped card is selected")
        XCTAssertNotEqual(current.value as? String, "Selected", "and the previous one isn't")
        XCTAssertTrue(app.navigationBars["Theme"].exists, "the picker stays on screen")
        snap(app, "appearance-2-picker-pine")
        try assertAccessible(app, within: Self.wholeCards(app, themes))

        app.navigationBars["Theme"].buttons.firstMatch.tap()
        XCTAssertTrue(wait(for: row, value: "Pine"), "Settings shows the new theme")
        snap(app, "appearance-3-settings-pine")

        app.terminate()
        let again = launch(extra: ["-QuickrKeepTheme"])
        let rowAgain = element(again, "settings.theme")
        XCTAssertTrue(rowAgain.waitForExistence(timeout: 15))
        XCTAssertEqual(rowAgain.value as? String, "Pine", "the theme persists across a relaunch")
    }

    /// At the largest accessibility text size every card reads its full name and fits the screen.
    @MainActor
    func testEveryCardFitsAtTheLargestTextSize() throws {
        let themes = try Self.themes()
        let app = launch(extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        let row = element(app, "settings.theme")
        XCTAssertTrue(element(app, "settings.serverURL").waitForExistence(timeout: 15))
        // Further down the list at this size.
        for _ in 0..<12 where !(row.exists && row.isHittable) { app.swipeUp() }
        XCTAssertTrue(row.isHittable, "the Theme row is reachable")
        row.tap()
        XCTAssertTrue(element(app, "theme.\(themes.defaultID)").waitForExistence(timeout: 5))
        snap(app, "appearance-xxxl")
        try assertAccessible(app, within: Self.wholeCards(app, themes))
        let width = app.windows.firstMatch.frame.width
        for (id, name) in themes.all {
            let card = element(app, "theme.\(id)")
            for _ in 0..<40 where !(card.exists && card.isHittable) { app.swipeUp() }
            XCTAssertTrue(card.exists && card.isHittable, "\(id) is reachable")
            XCTAssertEqual(card.label, name, "\(id) reads its full name")
            XCTAssertGreaterThanOrEqual(card.frame.minX, 0, "\(id) starts on screen")
            XCTAssertLessThanOrEqual(card.frame.maxX, width, "\(id) fits the screen width")
        }
        snap(app, "appearance-xxxl-end")
    }

    // MARK: - Helpers

    /// The cards wholly on screen: the audit's Dynamic Type check steps the text size itself, and a
    /// card cut by the window's edge then reads as unsupported (AccessibilitySupport's `midList`
    /// note). `.contrast` is out by default; the themes' contrast is the generator's (§2.4).
    @MainActor
    static func wholeCards(_ app: XCUIApplication, _ themes: Themes) -> [CGRect] {
        let window = app.windows.firstMatch.frame
        let frames = themes.all.map { app.descendants(matching: .any)["theme.\($0.id)"].firstMatch }
            .filter(\.exists).map(\.frame).filter { window.contains($0) }
        XCTAssertFalse(frames.isEmpty, "some cards are on screen")
        return frames
    }

    struct Themes {
        let defaultID: String
        let all: [(id: String, name: String)]
        var defaultName: String { all.first { $0.id == defaultID }?.name ?? "" }
    }

    /// `shared/fixtures/theme-vectors.json`, read from the source tree.
    static func themes(file: String = #filePath) throws -> Themes {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent()
            .appending(path: "../../shared/fixtures/theme-vectors.json").standardized
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let meta = try XCTUnwrap(json["meta"] as? [String: Any])
        let themes = try XCTUnwrap(json["themes"] as? [[String: Any]])
        return Themes(
            defaultID: try XCTUnwrap(meta["default"] as? String),
            all: try themes.map { (try XCTUnwrap($0["id"] as? String), try XCTUnwrap($0["name"] as? String)) })
    }

    @MainActor
    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments =
            ["-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrOpen", "quickr://settings"] + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func wait(for element: XCUIElement, value: String, timeout: TimeInterval = 5) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

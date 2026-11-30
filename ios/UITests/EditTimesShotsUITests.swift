import XCTest

/// The Edit times evidence screenshots (docs/evidence/edit-times/): Morning's finished run
/// (`-QuickrSeedTimedTopic`), its entry and the Edit times sheet, in light, dark and at the
/// largest accessibility size. It uses only what main had too, so the same test takes the
/// "before" shots on a main build; on this branch it also opens the sheet from Dress's row.
final class EditTimesShotsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        XCUIDevice.shared.appearance = .light
    }

    @MainActor
    func testEditTimesShots() {
        let variants: [(XCUIDevice.Appearance, [String], String)] = [
            (.light, [], "light"), (.dark, [], "dark"),
            (.light, ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"], "xxxl"),
        ]
        for (appearance, extra, name) in variants {
            XCUIDevice.shared.appearance = appearance
            let app = XCUIApplication()
            app.launchArguments =
                [
                    "-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrOpen", "quickr://t/morning",
                    "-QuickrSeedTimedTopic",
                ] + extra
            app.launch()
            XCTAssertTrue(element("overview.timing.median", in: app).waitForExistence(timeout: 20))
            selectTopicTab("Entries", in: app)
            let row = element("entry.\(TimingUITests.entryId)", in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.tap()
            XCTAssertTrue(element("entry.timing.total", in: app).waitForExistence(timeout: 15))
            snap(app, "entry-\(name)")

            let edit = element("entry.timing.edit", in: app)
            for _ in 0..<6 where !edit.isHittable { app.swipeUp() }
            edit.tap()
            XCTAssertTrue(app.textFields["timing.startedAt"].waitForExistence(timeout: 10))
            snap(app, "sheet-\(name)")
            app.buttons["timing.cancel"].tap()

            // This branch: Dress's row opens the sheet at Dress's end, marked (on main the tap
            // does nothing, and there's no shot).
            let dressEnd = app.buttons["timing.segment1.end.step.-10"]
            let dress = element("entry.timing.segment.1", in: app)
            if dress.exists {
                for _ in 0..<6 where !dress.isHittable { app.swipeUp() }
                dress.tap()
                if dressEnd.waitForExistence(timeout: 5) {
                    Thread.sleep(forTimeInterval: 1)
                    snap(app, "sheet-from-row-\(name)")
                }
            }
            app.terminate()
        }
    }

    @MainActor
    private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    @MainActor
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

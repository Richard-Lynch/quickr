import XCTest

// The time per lap type and its target, on the fake server's "TikTok" (`-QuickrSeedTikTok`: lap
// types Run and Rest): the run screen's cells (`run.sum.<key>`), a target set from a cell, and the
// home card's line (`tile.tiktok.sums`). Each step attaches a screenshot, so the run shows the
// screens too, the hold pad among them (it is hidden from accessibility, so no query finds it).
extension RunUITests {
    func testLapSumsATargetAndTheCardLine() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok",
            "-QuickrOpen", "quickr://t/tiktok/run",
        ]
        app.launch()
        let find = { (id: String) in app.descendants(matching: .any)[id].firstMatch }
        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func wait(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 10) -> Bool {
            let predicate = NSPredicate(format: "label CONTAINS %@", text)
            return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: timeout)
                == .completed
        }

        let start = find("run.start")
        XCTAssertTrue(start.waitForExistence(timeout: 20), "run.start")
        start.tap()
        let primary = find("run.primary")
        XCTAssertTrue(primary.waitForExistence(timeout: 10))
        let runSum = find("run.sum.run")
        let restSum = find("run.sum.rest")
        XCTAssertTrue(runSum.waitForExistence(timeout: 5), "a cell per lap type")
        XCTAssertTrue(restSum.exists)
        XCTAssertTrue(wait(runSum, "Run"), runSum.label)

        // A target for Run: the cell says "of 0:02", and the time reaches it.
        runSum.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the target alert")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the target alert's field")
        field.tap()
        field.typeText("0:02")
        alert.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(wait(runSum, "of 0:02"), runSum.label)
        shot("sums-run-screen-target")

        // A lap: Rest is open and counts, Run stays where it was.
        Thread.sleep(forTimeInterval: 0.6)  // past the tap cooldown
        primary.tap()
        XCTAssertTrue(wait(find("run.segment"), "Rest 1"))
        XCTAssertTrue(wait(restSum, "1 second", timeout: 15), restSum.label)
        shot("sums-run-screen-rest")

        // Home: the card's line has both types and the target.
        app.navigationBars.buttons.firstMatch.tap()
        let line = find("tile.tiktok.sums")
        XCTAssertTrue(line.waitForExistence(timeout: 10), "the card's sums line")
        XCTAssertTrue(wait(line, "Run"), line.label)
        XCTAssertTrue(line.label.contains("Rest"), line.label)
        XCTAssertTrue(line.label.contains(" of "), line.label)
        shot("sums-home-card")
        app.terminate()
    }
}

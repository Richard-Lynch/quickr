import XCTest

/// M2-1 (run-epic.md §3.1, https://github.com/Richard-Lynch/quickr/issues/444): how long a run
/// tap takes to reach the write, the screen, the Live Activity's update and the widgets' reload,
/// on the three in-app paths: the hold pad, the run screen's Lap button and the home card's.
/// The app measures itself (`RunLatency`) and shows the summary as `perf.runLatency`'s label
/// (`-QuickrRunLatency`); this taps and reads it, twenty taps a path. Real time, so only with
/// `QUICKR_UIT_PERF=1` (`scripts/perf-run-tap.sh`); in the UI plan it skips itself, like
/// `PerfLaunchUITests`. No budget is asserted: a simulator isn't the phone, and M2-1 reports, it
/// doesn't gate.
@MainActor
final class PerfRunTapUITests: XCTestCase {
    private static let taps = 20
    /// Past the 450 ms cooldown and the widgets' 1 s settle, so each tap has its own reload.
    private static let gap: TimeInterval = 1.3

    override nonisolated func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["QUICKR_UIT_PERF"] == "1" else {
            throw XCTSkip("Real-time tap measurements only (scripts/perf-run-tap.sh)")
        }
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        // TikTok: no steps, lap types Run and Rest, so the pad is offered and Lap is the primary.
        // Real ActivityKit, so `tap.activity` ends at a real `Activity.update`.
        app.launchArguments = [
            "-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok", "-QuickrRunLatency",
            "-QuickrLiveActivities", "-QuickrOpen", "quickr://t/tiktok/run",
        ]
        app.launch()
        return app
    }

    /// The app's summary: one line per interval and surface.
    private func report(_ app: XCUIApplication) -> String {
        let probe = app.descendants(matching: .any)["perf.runLatency"].firstMatch
        return probe.waitForExistence(timeout: 5) ? probe.label : ""
    }

    /// `n=` of `interval` on `surface` in `report`; 0 without the line.
    private func count(_ report: String, _ interval: String, _ surface: String) -> Int {
        for line in report.split(separator: "\n") where line.hasPrefix("\(interval) \(surface) ") {
            for field in line.split(separator: " ") where field.hasPrefix("n=") { return Int(field.dropFirst(2)) ?? 0 }
        }
        return 0
    }

    func testTapToFrame() {
        let app = launch()
        let find = { (id: String) in app.descendants(matching: .any)[id].firstMatch }
        let taps = Self.taps

        // The hold pad: the first press starts the run; each press and each lift is one touch.
        let pad = find("run.holdPad")
        XCTAssertTrue(pad.waitForExistence(timeout: 20), "the pad, before the run")
        for _ in 0..<taps {
            pad.press(forDuration: 0.7)
            Thread.sleep(forTimeInterval: Self.gap)
        }

        // The run screen's Lap.
        let primary = find("run.primary")
        XCTAssertTrue(primary.waitForExistence(timeout: 10), "the open run's Lap")
        for _ in 0..<taps {
            primary.tap()
            Thread.sleep(forTimeInterval: Self.gap)
        }

        // The home card's Lap.
        app.navigationBars.buttons.firstMatch.tap()
        let card = find("tile.tiktok.run")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the card's primary")
        for _ in 0..<taps {
            card.tap()
            Thread.sleep(forTimeInterval: Self.gap)
        }

        let report = report(app)
        print("PERF run latency (ms), \(taps) taps a path:\n\(report)")
        let attachment = XCTAttachment(string: report)
        attachment.name = "run-latency"
        attachment.lifetime = .keepAlways
        add(attachment)
        for surface in ["run.pad", "run.button", "home.card"] {
            for interval in ["tap.write", "tap.state", "tap.frame"] {
                XCTAssertGreaterThanOrEqual(
                    count(report, interval, surface), taps, "\(interval) on \(surface) in:\n\(report)")
            }
        }
        app.terminate()
    }
}

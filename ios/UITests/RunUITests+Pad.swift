import XCTest

// The hold pad (run-epic.md §2.9, stream 6), on the fake server's TikTok with the lap types
// Inhale, Hold, Exhale and Rest (`-QuickrSeedTikTok -QuickrSmokeLaps`): press Inhale, slide past
// the ring for Hold and again for Exhale, lift for Rest; the lift's 5-second grace window; the
// Undo chip; the Pad or Buttons switch; the rhythm track. The screenshots are the proof shots.
//
// A gesture blocks the test until the finger is up (and XCUITest refuses one off the main thread),
// so these read what a gesture left behind; the pad under the finger is in the proof recording.
extension RunUITests {
    /// The app on TikTok's run screen, idle, and what the pad tests read.
    @MainActor
    private struct Pad {
        let app = XCUIApplication()
        let test: XCTestCase

        init(_ test: XCTestCase, extra: [String] = []) {
            self.test = test
            app.launchArguments =
                [
                    "-QuickrUITest", "-QuickrServer", "https://quickr.test", "-QuickrSeedTikTok", "-QuickrSmokeLaps",
                    "-QuickrOpen", "quickr://t/tiktok/run",
                ] + extra
            app.launch()
            XCTAssertTrue(find("run.start").waitForExistence(timeout: 20), "idle: Start is there")
        }

        func find(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
        var pad: XCUIElement { find("run.holdPad") }
        var segment: XCUIElement { find("run.segment") }
        func row(_ lap: Int) -> XCUIElement { find("run.step.lap.\(lap)") }

        /// A point on the pad's left, with room to slide right.
        var origin: XCUICoordinate { pad.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)) }

        func wait(_ element: XCUIElement, _ key: String = "label", has text: String, timeout: TimeInterval = 10) -> Bool {
            let predicate = NSPredicate(format: "%K CONTAINS %@", key, text)
            return XCTWaiter().wait(
                for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
        }

        func shot(_ name: String) {
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            test.add(attachment)
        }

        /// Press for `press` seconds, slide `distance` points right at `velocity` points a second,
        /// hold for `hold` seconds, lift. At 80 points a second the ring is 64 points: 80 points is
        /// one slide (Hold), 170 two (Hold, then Exhale).
        func slide(press: TimeInterval = 1, by distance: CGFloat, velocity: CGFloat = 80, hold: TimeInterval = 1) {
            let from = origin
            from.press(
                forDuration: press, thenDragTo: from.withOffset(CGVector(dx: distance, dy: 0)),
                withVelocity: XCUIGestureVelocity(velocity), thenHoldForDuration: hold)
        }
    }

    /// Press, slide twice, lift: Inhale, Hold, Exhale, Rest, one lap each. After the window, a
    /// press and a lift from Inhale: Inhale 2 and Rest 2, with no Hold or Exhale of no length.
    func testOnePressRecordsACycleWithNoFillerLaps() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5), "the pad, before the run")
        XCTAssertTrue(pad.pad.label.contains("Inhale"), pad.pad.label)
        pad.shot("pad-at-rest")

        pad.slide(by: 170)  // Inhale for a second, Hold, Exhale, lift
        XCTAssertTrue(pad.wait(pad.pad, "value", has: "Press to continue Exhale"), "\(pad.pad.value ?? "")")
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), pad.segment.label)
        XCTAssertTrue(pad.wait(pad.row(1), has: "Inhale 1"), pad.row(1).label)
        XCTAssertTrue(pad.row(2).label.contains("Hold 1"), pad.row(2).label)
        XCTAssertTrue(pad.row(3).label.contains("Exhale 1"), pad.row(3).label)
        XCTAssertTrue(pad.row(4).label.contains("Rest 1"), pad.row(4).label)
        XCTAssertFalse(pad.row(5).exists, "four laps, no more")
        pad.shot("pad-after-a-cycle")

        // Past the window: the next press is a new cycle, and lifting from Inhale skips the rest.
        Thread.sleep(forTimeInterval: 5.5)
        pad.pad.press(forDuration: 1)
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 2"), pad.segment.label)
        XCTAssertTrue(pad.row(5).label.contains("Inhale 2"), pad.row(5).label)
        XCTAssertTrue(pad.row(6).label.contains("Rest 2"), pad.row(6).label)
        XCTAssertFalse(pad.row(7).exists, "Inhale 2 then Rest 2: no filler laps")
        pad.app.terminate()
    }

    /// A press that starts the run, two flicked slides and the lift, all inside the buttons' 450 ms
    /// cooldown, through the app's real writer: every one is recorded.
    func testTwoQuickSlidesAndALiftAreAllRecorded() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        // 0.05 s down, 150 points at 1000 points a second (0.15 s), 0.05 s, up.
        pad.slide(press: 0.05, by: 150, velocity: 1000, hold: 0.05)
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), pad.segment.label)
        XCTAssertTrue(pad.wait(pad.row(1), has: "Inhale 1"), pad.row(1).label)
        XCTAssertTrue(pad.row(2).label.contains("Hold 1"), pad.row(2).label)
        XCTAssertTrue(pad.row(3).label.contains("Exhale 1"), pad.row(3).label)
        XCTAssertFalse(pad.row(5).exists)
        XCTAssertFalse(pad.find("run.holdPad.notSaved").exists, "every write was taken")
        pad.app.terminate()
    }

    /// O4: lift from Hold, press again after two seconds. One Hold whose time includes the two
    /// seconds, no Rest row and no pause.
    func testRepressInsideGraceWindowLeavesOneUnbrokenLapAndNoRest() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        pad.slide(by: 80)  // Inhale, then Hold for a second, lift
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), "Rest is written at the lift: \(pad.segment.label)")
        Thread.sleep(forTimeInterval: 2)

        pad.pad.press(forDuration: 4)
        // Lifted again: Hold was one lap, at least its second, the two the finger was up and the
        // four of the second press.
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), pad.segment.label)
        XCTAssertTrue(pad.row(1).label.contains("Inhale 1"), pad.row(1).label)
        XCTAssertTrue(pad.row(2).label.contains("Hold 1"), "one Hold: \(pad.row(2).label)")
        XCTAssertTrue(pad.row(3).label.contains("Rest 1"), "the first Rest left no row: \(pad.row(3).label)")
        XCTAssertFalse(pad.row(4).exists, "Inhale 1, Hold 1, Rest 1")
        XCTAssertFalse(pad.app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'paused'")).firstMatch.exists)
        let hold = pad.find("run.sum.hold")
        XCTAssertTrue(hold.waitForExistence(timeout: 5))
        XCTAssertTrue(
            (6...13).contains { hold.label.contains("\($0) seconds") }, "Hold kept the seconds between: \(hold.label)")
        pad.app.terminate()
    }

    /// No press inside the window: Rest stands, counted from the lift, not from the window's end.
    func testGraceWindowExpiryKeepsRestFromTheLiftInstant() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        pad.pad.press(forDuration: 2)
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), pad.segment.label)
        XCTAssertTrue(pad.wait(pad.pad, "value", has: "Press to continue Inhale"), "\(pad.pad.value ?? "")")
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(pad.pad.value as? String, "", "the window is over: the pad is at rest")
        XCTAssertFalse(pad.find("run.holdPad.newCycle").exists)
        XCTAssertTrue(pad.segment.label.contains("Rest 1"), pad.segment.label)
        let rest = pad.find("run.sum.rest")
        XCTAssertTrue(
            (6...12).contains { rest.label.contains("\($0) seconds") }, "Rest counts from the lift: \(rest.label)")
        let inhale = pad.find("run.sum.inhale")
        XCTAssertTrue((1...3).contains { inhale.label.contains("\($0) second") }, inhale.label)
        pad.app.terminate()
    }

    /// The countdown: after a lift the pad says "Press to continue", with "New Inhale" beside it,
    /// for five seconds. "New Inhale" ends the window and opens the next cycle.
    func testCountdownRingShowsDuringTheWindow() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        pad.slide(by: 80, hold: 0.5)
        XCTAssertTrue(pad.wait(pad.pad, "value", has: "Press to continue Hold"), "\(pad.pad.value ?? "")")
        let new = pad.find("run.holdPad.newCycle")
        XCTAssertTrue(new.exists, "New Inhale")
        Thread.sleep(forTimeInterval: 0.6)
        pad.shot("pad-countdown-1s")
        Thread.sleep(forTimeInterval: 3)
        pad.shot("pad-countdown-4s")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(pad.pad.value as? String, "", "over after five seconds")
        XCTAssertFalse(new.exists)

        // A second lift has a window of its own; New Inhale ends it.
        pad.pad.press(forDuration: 1)
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 2"), pad.segment.label)
        XCTAssertTrue(new.waitForExistence(timeout: 2))
        new.tap()
        XCTAssertTrue(pad.wait(pad.segment, has: "Inhale 3"), pad.segment.label)
        XCTAssertEqual(pad.pad.value as? String, "")
        pad.app.terminate()
    }

    /// "Undo Hold" for five seconds after the slide: it removes that lap, so Inhale ran on.
    func testUndoChipAfterAWrongSlide() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        pad.slide(by: 80, hold: 0.5)
        XCTAssertTrue(pad.wait(pad.row(2), has: "Hold 1"), pad.row(2).label)
        let undo = pad.find("run.holdPad.undo")
        XCTAssertTrue(undo.waitForExistence(timeout: 2), "the chip")
        XCTAssertEqual(undo.label, "Undo Hold")
        pad.shot("pad-undo-chip")
        undo.tap()
        XCTAssertTrue(pad.wait(pad.row(2), has: "Rest 1"), "Hold is gone: \(pad.row(2).label)")
        XCTAssertTrue(pad.row(1).label.contains("Inhale 1"), pad.row(1).label)
        XCTAssertFalse(pad.row(3).exists)
        XCTAssertFalse(undo.exists)
        pad.app.terminate()
    }

    /// Pad or Buttons, remembered for the topic across a relaunch.
    func testInputModeIsRemembered() {
        var pad = Pad(self)
        let mode = { (pad: Pad, name: String) in pad.app.segmentedControls["run.inputMode"].buttons[name] }
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5), "Pad by default")
        XCTAssertTrue(mode(pad, "Pad").isSelected)
        mode(pad, "Buttons").tap()
        XCTAssertTrue(pad.pad.waitForNonExistence(timeout: 5), "Buttons mode has no pad")
        XCTAssertTrue(pad.find("run.start").exists)
        pad.shot("pad-buttons-mode")
        pad.app.terminate()

        pad = Pad(self)
        XCTAssertTrue(mode(pad, "Buttons").waitForExistence(timeout: 5))
        XCTAssertTrue(mode(pad, "Buttons").isSelected, "remembered")
        XCTAssertFalse(pad.pad.exists)
        // Back to the default for the tests after this one.
        mode(pad, "Pad").tap()
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        pad.app.terminate()
    }

    /// On a press the circle shrinks to the ring round the finger, in the stage's colour; a slide
    /// past it opens Hold.
    func testPadShrinksToRingOnPress() {
        let pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        XCTAssertEqual(pad.pad.value as? String, "", "at rest: the full circle")
        // Three seconds on Inhale's ring, a slide past it, three on Hold's, lift. (What the pad
        // draws under the finger is in the run's recording: a gesture blocks the test.)
        pad.slide(press: 3, by: 80, hold: 3)
        XCTAssertTrue(pad.wait(pad.pad, "value", has: "Press to continue Hold"), "\(pad.pad.value ?? "")")
        XCTAssertTrue(pad.row(2).label.contains("Hold 1"), pad.row(2).label)
        XCTAssertTrue(pad.wait(pad.segment, has: "Rest 1"), pad.segment.label)
        pad.app.terminate()
    }

    /// The rhythm track (a prototype, §2.10) is there only with its setting on.
    func testRhythmTrackOnlyWithDebugSetting() {
        var pad = Pad(self)
        XCTAssertTrue(pad.pad.waitForExistence(timeout: 5))
        XCTAssertFalse(pad.find("run.rhythmTrack").exists, "off by default")
        pad.app.terminate()

        pad = Pad(self, extra: ["-debug.rhythmTrack", "YES"])
        XCTAssertTrue(pad.find("run.rhythmTrack").waitForExistence(timeout: 5), "with the setting")
        // Wobble inside the ring for a few seconds: movement, and no swap.
        pad.slide(press: 1, by: 40, velocity: 40, hold: 2)
        pad.shot("pad-rhythm-track")
        XCTAssertTrue(pad.wait(pad.row(2), has: "Rest 1"), "40 points is inside the ring: \(pad.row(2).label)")
        pad.app.terminate()
    }
}

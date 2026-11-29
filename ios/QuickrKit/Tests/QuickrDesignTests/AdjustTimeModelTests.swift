import Foundation
import QuickrUI
import Testing

/// lap-move.md §4.1, §5.2 (QuickrUI `AdjustTimeModelTests`): the adjust-time sheet's model.
/// Clamping, chip enablement at the edges, the readout text, the frozen anchor, Confirm disabled
/// at the anchor, and the re-check's recomputed range.
@Suite struct AdjustTimeModelTests {
    static let utc = TimeZone(identifier: "UTC")!
    /// 14:03:01 UTC on 2026-10-23, the sheet's "now".
    static let anchor = 1_792_764_181_000
    static func s(_ seconds: Int) -> Int { anchor + seconds * 1000 }

    /// A run started two minutes ago: the range is the floor + 1 ms to now.
    static func model(lo: Int = s(-120) + 1) -> AdjustTimeModel {
        AdjustTimeModel(anchor: anchor, range: lo...anchor)
    }

    @Test func startsAtTheFrozenAnchorWithConfirmDisabled() {
        var m = Self.model()
        #expect(m.value == Self.anchor)
        #expect(m.anchor == Self.anchor)
        #expect(!m.canConfirm, "nothing to backdate at the anchor")
        #expect(m.readout(timeZone: Self.utc) == "Now · 14:03:01")
        m.step(-30)
        #expect(m.anchor == Self.anchor, "the anchor never moves")
        #expect(m.canConfirm)
        m.step(-5)
        m.stepForward()
        m.scrub(to: 0)
        #expect(m.value == Self.anchor)
        #expect(!m.canConfirm, "back at the anchor")
    }

    @Test func theLiveChipsAreTheD4Set() {
        #expect(AdjustTimeModel.earlierSteps == [-300, -60, -30, -10, -5])
        #expect(
            AdjustTimeModel.earlierSteps.map(AdjustTimeModel.stepText) == [
                "−5 min", "−1 min", "−30 s", "−10 s", "−5 s",
            ])
        #expect(AdjustTimeModel.earlierSteps.map(AdjustTimeModel.stepId) == ["-300", "-60", "-30", "-10", "-5"])
        #expect(AdjustTimeModel.stepId(10) == "+10")
        #expect(AdjustTimeModel.stepLabel(-5) == "5 seconds earlier")
        #expect(AdjustTimeModel.stepLabel(-60) == "1 minute earlier")
        #expect(AdjustTimeModel.stepLabel(-300) == "5 minutes earlier")
        #expect(AdjustTimeModel.stepLabel(10) == "10 seconds later")
    }

    @Test func readoutShowsTheOffsetAndTheClockTime() {
        var m = Self.model()
        m.step(-30)
        #expect(m.readout(timeZone: Self.utc) == "30 s ago · 14:02:31")
        #expect(m.spokenReadout(timeZone: Self.utc) == "30 seconds ago, 14:02:31")
        #expect(m.confirmTitle(verb: "Lap") == "Lap 0:30 ago")
        m.step(-60)
        #expect(m.readout(timeZone: Self.utc) == "1 min 30 s ago · 14:01:31")
        #expect(m.spokenReadout(timeZone: Self.utc) == "1 minute 30 seconds ago, 14:01:31")
        #expect(AdjustTimeModel.ago(60_000) == "1 min ago")
        #expect(AdjustTimeModel.ago(999) == "Now", "whole seconds")
        #expect(AdjustTimeModel.spokenAgo(1000) == "1 second ago")
    }

    @Test func chipsThatWouldLeaveTheRangeAreDisabled() {
        var m = Self.model()  // 120 s back is the floor (exclusive): the bottom is 119.999 s back
        #expect(!m.canStep(-300))
        #expect(m.canStep(-60))
        #expect(m.canStep(-30))
        #expect(m.canStep(-5))
        m.step(-300)
        #expect(m.value == Self.anchor, "a disabled chip does nothing")
        m.step(-60)
        m.step(-30)
        m.step(-10)
        m.step(-10)
        #expect(m.value == Self.s(-110))
        #expect(!m.canStep(-60))
        #expect(!m.canStep(-30))
        #expect(!m.canStep(-10), "120 s back is the floor itself")
        #expect(m.canStep(-5))
        m.step(-5)
        #expect(!m.canStep(-5), "at 115 s back, −5 s would reach the floor")
    }

    @Test func theFineStepperAndTheScrubberClampToTheRange() {
        var m = Self.model()
        #expect(!m.canStepForward, "the top is now")
        #expect(m.canStepBack)
        m.stepForward()
        #expect(m.value == Self.anchor)
        // The scrubber, in whole seconds from the anchor: the bottom rounds up inside the range.
        #expect(m.scrubberBounds == -119...0)
        m.scrub(to: -500)
        #expect(m.value == Self.s(-120) + 1, "clamped to the range's bottom")
        #expect(m.scrubberPosition == -119)
        #expect(!m.canStepBack)
        m.stepBack()
        #expect(m.value == Self.s(-120) + 1)
        m.stepForward()
        #expect(m.value == Self.s(-119) + 1)
        m.set(Self.s(10))
        #expect(m.value == Self.anchor, "never after now")
    }

    @Test func anAnchorOutsideTheRangeIsClampedIntoIt() {
        let m = AdjustTimeModel(anchor: Self.anchor, range: Self.s(-120)...Self.s(-60))
        #expect(m.value == Self.s(-60))
        #expect(m.canConfirm)
        let none = AdjustTimeModel(anchor: Self.anchor, range: nil)
        #expect(!none.canConfirm)
        #expect(!none.canStep(-5) && !none.canStepBack && !none.canStepForward)
        #expect(none.scrubberBounds == 0...0)
    }

    @Test func theRecheckRecomputesTheRangeAndClampsTheValue() {
        var m = Self.model()
        m.step(-60)
        #expect(m.note == nil)
        // Another device's lap arrived at 40 s back: the floor moved after the value.
        m.changed(range: (Self.s(-40) + 1)...(Self.anchor + 5000))
        #expect(m.note == .changed)
        #expect(m.note?.text == "Something changed on this run. Pick the time again.")
        #expect(m.range == (Self.s(-40) + 1)...Self.anchor, "never past the frozen anchor")
        #expect(m.value == Self.s(-40) + 1)
        #expect(m.canConfirm)
        // Then nothing: only Cancel.
        m.changed(range: nil)
        #expect(m.note == .empty)
        #expect(m.note?.text == "Nothing to backdate now.")
        #expect(m.range == nil)
        #expect(!m.canConfirm)
        #expect(!m.canStep(-5))
        // A recomputed range wholly after the anchor is empty too.
        var late = Self.model()
        late.changed(range: Self.s(5)...Self.s(10))
        #expect(late.note == .empty)
    }

    // MARK: - Move (Phase B, lap-move.md §4.1, D4)

    /// A boundary at the anchor, movable 40 s earlier and 70 s later (exclusive window).
    static func move(lo: Int = s(-40), hi: Int = s(70)) -> AdjustTimeModel {
        AdjustTimeModel(anchor: anchor, range: (lo + 1)...(hi - 1), mode: .move)
    }

    @Test func moveChipsAreTheD4SetInTwoRows() {
        let m = Self.move()
        #expect(m.mode == .move)
        #expect(m.stepRows == [[-30, -10, -5, 5, 10, 30], [-60, 60]])
        #expect(AdjustTimeModel.moveStepRows.flatMap { $0 }.map(AdjustTimeModel.stepId) == [
            "-30", "-10", "-5", "+5", "+10", "+30", "-60", "+60",
        ])
        #expect(AdjustTimeModel.moveStepRows[1].map(AdjustTimeModel.stepText) == ["−1 min", "+1 min"])
        #expect(AdjustTimeModel.stepLabel(60) == "1 minute later")
        // The backdate sheet keeps its single row.
        #expect(Self.model().stepRows == [AdjustTimeModel.earlierSteps])
        #expect(Self.model().mode == .backdate)
    }

    @Test func moveStartsAtTheBoundaryWithConfirmDisabled() {
        var m = Self.move()
        #expect(m.value == Self.anchor)
        #expect(!m.canConfirm, "nothing to move at the anchor")
        #expect(m.readout(timeZone: Self.utc) == "0:00 · 14:03:01")
        #expect(m.spokenReadout(timeZone: Self.utc) == "unchanged, 14:03:01")
        m.step(10)
        m.stepForward()
        m.stepForward()
        #expect(m.value == Self.s(12))
        #expect(m.canConfirm)
        #expect(m.readout(timeZone: Self.utc) == "+0:12 · 14:03:13")
        #expect(m.spokenReadout(timeZone: Self.utc) == "12 seconds later, 14:03:13")
        #expect(m.confirmTitle(verb: "Move", timeZone: Self.utc) == "Move to 14:03:13")
        m.step(-30)
        m.step(-10)
        m.stepForward()
        m.stepForward()
        #expect(m.value == Self.s(-26))
        #expect(m.readout(timeZone: Self.utc) == "−0:26 · 14:02:35")
        #expect(m.spokenReadout(timeZone: Self.utc) == "26 seconds earlier, 14:02:35")
        #expect(m.confirmTitle(verb: "Move", timeZone: Self.utc) == "Move to 14:02:35")
        m.scrub(to: 0)
        #expect(!m.canConfirm, "back at the anchor")
        #expect(AdjustTimeModel.signed(-90_000) == "−1:30")
        #expect(AdjustTimeModel.spokenSigned(-90_000) == "1 minute 30 seconds earlier")
    }

    @Test func moveChipsStopAtTheWindowOnBothSides() {
        var m = Self.move()
        #expect(m.canStep(-30) && !m.canStep(-60), "−60 s passes the previous boundary")
        #expect(m.canStep(60), "+60 s is inside the 70 s window")
        m.step(60)
        #expect(!m.canStep(10), "+70 s is the next boundary itself (exclusive)")
        #expect(m.canStep(5))
        #expect(m.scrubberBounds == -39...69)
        m.scrub(to: 500)
        #expect(m.value == Self.s(70) - 1, "clamped to the window's top")
        #expect(!m.canStepForward)
        m.scrub(to: -500)
        #expect(m.value == Self.s(-40) + 1)
        #expect(!m.canStepBack)
    }

    @Test func aMovesRecheckTakesTheRecomputedWindowAsItIs() {
        var m = Self.move()
        m.step(30)
        // The next boundary moved to 20 s after the anchor elsewhere: the window shrank.
        m.changed(range: (Self.s(-40) + 1)...(Self.s(20) - 1))
        #expect(m.note == .changed)
        #expect(m.range == (Self.s(-40) + 1)...(Self.s(20) - 1), "not capped at the anchor")
        #expect(m.value == Self.s(20) - 1)
        #expect(m.canConfirm)
        m.changed(range: nil)
        #expect(m.note == .emptyMove)
        #expect(m.note?.text == "This time can’t be moved now.")
        #expect(!m.canConfirm)
    }
}

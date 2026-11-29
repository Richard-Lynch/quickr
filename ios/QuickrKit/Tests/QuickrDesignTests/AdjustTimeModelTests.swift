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
}

import Foundation
import QuickrCore
import Testing

/// run-epic.md §2.9, stream 6: the hold pad's gesture model. Press opens the first type, a slide
/// past the ring in any direction the next, the lift the last; the lift's grace window (O4) and
/// the Undo chip.
@Suite struct HoldPadModelTests {
    typealias Event = HoldPadModel.Event
    typealias Point = HoldPadModel.Point

    static let smoke = ["inhale", "hold", "exhale", "rest"]
    static let origin = Point(x: 100, y: 100)

    /// A pad pressed at `origin` at `time`, on a run resting.
    static func pressed(_ types: [String] = smoke, time: Int = 0) -> HoldPadModel {
        var pad = HoldPadModel(types: types)
        _ = pad.press(at: origin, time: time, open: types.last)
        return pad
    }

    /// A slow slide of `distance` points along `angle`, from `from`, ending at `time`: one sample,
    /// long after the one before, so the speed reads as a drift.
    static func slide(
        _ pad: inout HoldPadModel, from: Point, by distance: Double = 70, angle: Double = 0, time: Int
    ) -> (events: [Event], at: Point) {
        let to = Point(x: from.x + distance * cos(angle), y: from.y + distance * sin(angle))
        return (pad.move(to: to, time: time), to)
    }

    static func types(_ events: [Event]) -> [String] {
        events.map {
            switch $0 {
            case .start: "start"
            case .lap(let type, _, _): type
            case .remove: "remove"
            }
        }
    }

    @Test func testPressOpensFirstType() {
        var idle = HoldPadModel(types: Self.smoke)
        #expect(idle.press(at: Self.origin, time: 10, open: nil) == [.start], "an idle topic: the start opens it")
        #expect(idle.phase == .pressed(stage: 0))
        #expect(idle.centre == Self.origin)

        var resting = HoldPadModel(types: Self.smoke)
        #expect(resting.press(at: Self.origin, time: 10, open: "rest") == [.lap(lapType: "inhale", at: 10, token: 0)])

        var there = HoldPadModel(types: Self.smoke)
        #expect(there.press(at: Self.origin, time: 10, open: "inhale").isEmpty, "the first type is open already")
        #expect(there.phase == .pressed(stage: 0))
    }

    @Test func testLiftFromInhaleSendsOnlyRest() {
        var pad = Self.pressed()
        let events = pad.lift(time: 3000)
        #expect(events == [.lap(lapType: "rest", at: 3000, token: 1)], "no Hold and no Exhale: skipped stages record nothing")
    }

    @Test func testTwoCrossingsSendHoldThenExhale() {
        var pad = Self.pressed()
        let first = Self.slide(&pad, from: Self.origin, time: 1000)
        let second = Self.slide(&pad, from: first.at, time: 2000)
        #expect(Self.types(first.events + second.events) == ["hold", "exhale"])
        #expect(pad.phase == .pressed(stage: 2))
        #expect(Self.types(pad.lift(time: 3000)) == ["rest"])
    }

    @Test(arguments: [0.0, Double.pi / 2, Double.pi, -Double.pi / 2, 2.2])
    func testAnyDirectionOpensNextStage(angle: Double) {
        var pad = Self.pressed()
        let first = Self.slide(&pad, from: Self.origin, angle: angle, time: 1000)
        #expect(Self.types(first.events) == ["hold"])
        // Back the way it came: still the next stage, never the one before.
        let second = Self.slide(&pad, from: first.at, angle: angle + .pi, time: 2000)
        #expect(Self.types(second.events) == ["exhale"])
    }

    @Test func testCrossingAtLastMiddleStageDoesNothing() {
        var pad = Self.pressed()
        let first = Self.slide(&pad, from: Self.origin, time: 1000)
        let second = Self.slide(&pad, from: first.at, time: 2000)
        let third = Self.slide(&pad, from: second.at, by: 200, time: 3000)
        #expect(third.events.isEmpty, "only the lift opens the last type")
        #expect(pad.phase == .pressed(stage: 2))
        #expect(pad.nextType == "rest")
    }

    @Test func testQuickDoubleCrossingRecordsShortLap() {
        var pad = Self.pressed()
        // A flick: 40 points every 20 ms.
        var events: [Event] = []
        for step in 1...4 {
            events += pad.move(to: Point(x: 100 + Double(step) * 40, y: 100), time: step * 20)
        }
        #expect(Self.types(events) == ["hold", "exhale"], "Hold is recorded, as a short lap")
        guard case .lap(_, let holdAt, _) = events[0], case .lap(_, let exhaleAt, _) = events[1] else {
            Issue.record("two laps")
            return
        }
        #expect(exhaleAt - holdAt < 100)
    }

    @Test func testSlowDriftNeeds64Points() {
        var pad = Self.pressed()
        var events: [Event] = []
        // 5 points every 100 ms: 50 points a second.
        for step in 1...12 {
            events += pad.move(to: Point(x: 100 + Double(step) * 5, y: 100), time: step * 100)
        }
        #expect(events.isEmpty, "60 points of drift isn't a slide")
        events += pad.move(to: Point(x: 163, y: 100), time: 1300)
        #expect(events.isEmpty)
        events += pad.move(to: Point(x: 164, y: 100), time: 1400)
        #expect(Self.types(events) == ["hold"])
        #expect(HoldPadModel.threshold(speed: 0) == 64)
        #expect(HoldPadModel.threshold(speed: 360) == 46, "linear between")
    }

    @Test func testFlickSwapsAt28Points() {
        var pad = Self.pressed()
        // 14 points every 20 ms: 700 points a second.
        #expect(pad.move(to: Point(x: 114, y: 100), time: 20).isEmpty)
        #expect(Self.types(pad.move(to: Point(x: 128, y: 100), time: 40)) == ["hold"])
        #expect(HoldPadModel.threshold(speed: 600) == 28)
        #expect(HoldPadModel.threshold(speed: 2000) == 28)
    }

    @Test func testRingRecentresAfterASwap() {
        var pad = Self.pressed()
        let first = Self.slide(&pad, from: Self.origin, time: 1000)
        #expect(pad.centre == first.at, "the ring is round the finger again")
        // 60 points from the new centre is 130 from the press: measured from the new centre, no swap.
        let short = Self.slide(&pad, from: first.at, by: 60, time: 2000)
        #expect(short.events.isEmpty)
        #expect(Self.types(Self.slide(&pad, from: first.at, by: 64, time: 3000).events) == ["exhale"])
    }

    @Test func testLiftWritesRestAtTheLiftInstant() {
        var pad = Self.pressed()
        _ = Self.slide(&pad, from: Self.origin, time: 1000)
        #expect(pad.lift(time: 4321) == [.lap(lapType: "rest", at: 4321, token: 2)], "at once, not after the window")
        #expect(pad.phase == .grace(stage: 1, liftedAt: 4321, token: 2))
        #expect(pad.graceLeft(at: 5321) == 4000)
        pad.tick(9321)
        #expect(pad.phase == .rest, "no press: Rest stands, and nothing more is written")
    }

    @Test func testRepressInsideGraceWindowRemovesRestAndResumesSameStage() {
        var pad = Self.pressed()
        let hold = Self.slide(&pad, from: Self.origin, time: 1000)
        _ = pad.lift(time: 3000)
        let again = Point(x: 40, y: 60)
        #expect(pad.press(at: again, time: 5000, open: "rest") == [.remove(token: 2, at: 5000)])
        #expect(pad.phase == .pressed(stage: 1), "Hold again, not Inhale")
        #expect(pad.centre == again)
        // The press carries on as a normal press: it can slide on.
        _ = hold
        #expect(Self.types(Self.slide(&pad, from: again, time: 6000).events) == ["exhale"])
    }

    @Test func testRepressAfterFiveSecondsStartsNewCycle() {
        var pad = Self.pressed()
        _ = Self.slide(&pad, from: Self.origin, time: 1000)
        _ = pad.lift(time: 3000)
        #expect(pad.press(at: Self.origin, time: 8000, open: "rest") == [.lap(lapType: "inhale", at: 8000, token: 3)])
        #expect(pad.phase == .pressed(stage: 0))
    }

    @Test func testWindowEndsWhenAppLeavesForeground() {
        var pad = Self.pressed()
        _ = Self.slide(&pad, from: Self.origin, time: 1000)
        _ = pad.lift(time: 3000)
        pad.endWindow()
        #expect(pad.phase == .rest)
        #expect(pad.undo == nil)
        #expect(Self.types(pad.press(at: Self.origin, time: 4000, open: "rest")) == ["inhale"], "Rest stands")
    }

    @Test func testNewInhaleButtonEndsTheWindow() {
        var pad = Self.pressed()
        _ = pad.lift(time: 3000)
        #expect(pad.newCycle(time: 4000) == [.lap(lapType: "inhale", at: 4000, token: 2)])
        #expect(pad.phase == .rest)
        #expect(pad.press(at: Self.origin, time: 4500, open: "inhale").isEmpty, "Inhale is open: the press holds it")
        #expect(pad.newCycle(time: 4600).isEmpty, "only inside a window")
    }

    @Test func testSecondLiftGetsItsOwnWindow() {
        var pad = Self.pressed()
        _ = pad.lift(time: 1000)
        #expect(pad.press(at: Self.origin, time: 2000, open: "rest") == [.remove(token: 1, at: 2000)])
        #expect(pad.lift(time: 3000) == [.lap(lapType: "rest", at: 3000, token: 2)])
        #expect(pad.graceLeft(at: 3000) == 5000)
        #expect(pad.press(at: Self.origin, time: 7500, open: "rest") == [.remove(token: 2, at: 7500)])
        #expect(pad.phase == .pressed(stage: 0))
    }

    @Test func testCancelledTouchIsALift() {
        var pad = Self.pressed()
        #expect(pad.cancel(time: 2000) == [.lap(lapType: "rest", at: 2000, token: 1)])
        #expect(pad.graceToken == 1)
        #expect(pad.liftCount == 1)
        #expect(pad.lift(time: 2100).isEmpty, "once")
    }

    @Test(arguments: 2...5)
    func testStageMapForTwoToFiveTypes(count: Int) {
        let types = (0..<count).map { "t\($0)" }
        var pad = HoldPadModel(types: types)
        var seen = Self.types(pad.press(at: Self.origin, time: 0, open: types.last))
        var at = Self.origin
        // More slides than stages: the extra ones do nothing.
        for step in 1...6 {
            let slid = Self.slide(&pad, from: at, time: step * 1000)
            seen += Self.types(slid.events)
            at = slid.at
        }
        seen += Self.types(pad.lift(time: 9000))
        #expect(seen == types, "press the first, a slide for each middle one, the lift the last")
        #expect(!HoldPadModel(types: ["only"]).usable)
    }

    @Test func undoRemovesTheSlidesLapAndStepsBack() {
        var pad = Self.pressed()
        _ = Self.slide(&pad, from: Self.origin, time: 1000)
        #expect(pad.undo == HoldPadModel.Undo(stage: 1, token: 1, until: 6000))
        #expect(pad.undoSlide(time: 2000) == [.remove(token: 1, at: 2000)])
        #expect(pad.phase == .pressed(stage: 0), "Inhale carries on")
        #expect(pad.undo == nil)

        var late = Self.pressed()
        _ = Self.slide(&late, from: Self.origin, time: 1000)
        #expect(late.undoSlide(time: 6000).isEmpty, "the chip is gone after 5 s")

        // After the lift: the window resumes the stage before.
        var lifted = Self.pressed()
        _ = Self.slide(&lifted, from: Self.origin, time: 1000)
        _ = lifted.lift(time: 2000)
        #expect(lifted.undoSlide(time: 3000) == [.remove(token: 1, at: 3000)])
        #expect(lifted.phase == .grace(stage: 0, liftedAt: 2000, token: 2))
    }

    @Test func intensityIsTheShareOfTheRing() {
        var pad = Self.pressed()
        #expect(pad.intensity == 0)
        _ = pad.move(to: Point(x: 132, y: 100), time: 1000)
        #expect(pad.intensity == 0.5)
    }
}

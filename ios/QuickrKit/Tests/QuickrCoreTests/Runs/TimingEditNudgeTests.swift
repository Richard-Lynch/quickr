import Foundation
import QuickrCore
import Testing

/// The Edit times steppers (`TimingDraft.nudge`, the PWA's `withNudge`): a time moves by whole
/// steps, clamped onto its neighbours' exact instants, never across them; a step that can't move
/// it is off. Over `TimingEditTests.timing`: Shower 0:00–4:00.250 (paused 1:00–1:30), a lap to
/// 5:00, Dress to 9:00.
@Suite struct TimingEditNudgeTests {
    typealias T = TimingEditTests
    static let now = T.now

    @Test func tenSecondsEarlierThreeTimesMovesALapPointThirtySecondsAndTheDurationsFollow() throws {
        var d = T.draft()
        for _ in 0..<3 {
            let moved = d.nudge(.segmentEnd(1), by: -10, now: Self.now)
            #expect(moved)
        }
        #expect(d.segments[1].endedAt == T.at("07:04:30"))
        let r = T.check(d)
        #expect(r.errors.isEmpty)
        // The lap 0:59.750 → 0:29.750; Dress, which starts where it ends, 4:00 → 4:30.
        #expect(r.segments.map(\.activeMs) == [210_250, 29_750, 270_000])
        let edit = try #require(r.edit)
        #expect(edit.segments[1].endedAt == T.ms("07:04:30.000"))
        #expect(edit.segments[0].endedAt == T.ms("07:04:00.250"), "its neighbour keeps its milliseconds")
    }

    @Test func clampsOntoTheEarlierNeighboursExactInstantThenStops() throws {
        var d = T.draft()
        do {
            let moved = d.nudge(.segmentEnd(1), by: -60, now: Self.now)
            #expect(moved)
        }
        // 5:00 − 1:00 would cross Shower's end at 4:00.250: it stops there, to the millisecond.
        #expect(d.instant(of: .segmentEnd(1)) == T.ms("07:04:00.250"))
        #expect(d.nudgeTarget(.segmentEnd(1), by: -1, now: Self.now) == nil, "−1 s is off")
        do {
            let moved = d.nudge(.segmentEnd(1), by: -60, now: Self.now)
            #expect(!moved)
        }
        #expect(d.nudgeTarget(.segmentEnd(1), by: 1, now: Self.now) == T.ms("07:04:01.250"), "+1 s is on")
        let r = T.check(d)
        #expect(r.errors.isEmpty, "a zero-length lap is valid, as on the server")
        #expect(try #require(r.edit).segments[1].endedAt == T.ms("07:04:00.250"))
    }

    @Test func clampsAtTheLaterNeighbour() {
        var d = T.draft()
        do {
            let moved = d.nudge(.segmentEnd(1), by: 60, now: Self.now)
            #expect(moved)
        }
        do {
            let moved = d.nudge(.segmentEnd(1), by: 60, now: Self.now)
            #expect(moved)
        }
        do {
            let moved = d.nudge(.segmentEnd(1), by: 60, now: Self.now)
            #expect(moved)
        }
        do {
            let moved = d.nudge(.segmentEnd(1), by: 60, now: Self.now)
            #expect(moved)
        }
        #expect(d.instant(of: .segmentEnd(1)) == T.ms("07:09:00.000"), "Dress's end, not past it")
        #expect(d.nudgeTarget(.segmentEnd(1), by: 1, now: Self.now) == nil)
    }

    @Test func theStartAndTheRunsEndRespectThePauses() {
        var d = T.draft()
        // The start stops at the pause's start (1:00), before Shower's end: +1 min reaches it,
        // and a second can't move it.
        do {
            let moved = d.nudge(.start, by: 60, now: Self.now)
            #expect(moved)
        }
        #expect(d.instant(of: .start) == T.ms("07:01:00.000"))
        do {
            let moved = d.nudge(.start, by: 60, now: Self.now)
            #expect(!moved)
        }
        #expect(d.nudgeTarget(.start, by: 1, now: Self.now) == nil)
        // A pause's end stops at its own start; its start, at its end.
        var p = T.draft()
        do {
            let moved = p.nudge(.pauseEnd(0), by: -60, now: Self.now)
            #expect(moved)
        }
        #expect(p.instant(of: .pauseEnd(0)) == T.ms("07:01:00.000"), "onto its own start")
        #expect(p.nudgeTarget(.pauseStart(0), by: 1, now: Self.now) == nil, "the start can't pass its end")
    }

    @Test func theRunsEndStaysWithinTheFutureBound() {
        var d = T.draft()
        // `now` just after the run: the end can go at most `maxAheadMs` past it.
        let now = T.ms("07:09:00.000")
        do {
            let moved = d.nudge(.segmentEnd(2), by: 60, now: now)
            #expect(moved)
        }
        #expect(d.instant(of: .segmentEnd(2))! <= now + TimingDraft.maxAheadMs)
    }

    @Test func anUnparsableTimeCantBeNudged() {
        var d = T.draft()
        d.segments[1].endedAt = "nope"
        #expect(d.nudgeTarget(.segmentEnd(1), by: 1, now: Self.now) == nil)
        do {
            let moved = d.nudge(.segmentEnd(1), by: 1, now: Self.now)
            #expect(!moved)
        }
        // Its neighbours aren't bounded by it.
        #expect(d.nudgeTarget(.segmentEnd(2), by: -60, now: Self.now) == T.ms("07:08:00.000"))
        do {
            let moved = d.nudge(.segmentEnd(9), by: 1, now: Self.now)
            #expect(!moved, "out of range")
        }
    }

    @Test func skipsANeighbourThatDoesntParseAndBoundsByTheNextOne() {
        var d = T.draft()
        d.segments[1].endedAt = ""
        // Dress's end can't pass Shower's (4:00.250), past the blank lap.
        for _ in 0..<5 {
            let moved = d.nudge(.segmentEnd(2), by: -60, now: Self.now)
            #expect(moved)
        }
        #expect(d.instant(of: .segmentEnd(2)) == T.ms("07:04:00.250"))
        #expect(d.nudgeTarget(.segmentEnd(2), by: -1, now: Self.now) == nil)
        // A blank pause start: its end is bounded by the run's start, and bounds the start.
        var p = T.draft()
        p.pauses[0].start = ""
        #expect(p.nudgeRange(.pauseEnd(0), now: Self.now)?.range.lowerBound == T.ms("07:00:00.000"))
        #expect(p.nudgeRange(.start, now: Self.now)?.range.upperBound == T.ms("07:01:30.000"))
    }

    @Test func theStartStaysWithinSevenDaysOfTheRunsEnd() {
        let d = T.draft()
        #expect(d.nudgeRange(.start, now: Self.now)?.range.lowerBound == T.ms("07:09:00.000") - RunFold.maxRunMs)
        #expect(
            d.nudgeRange(.segmentEnd(2), now: Self.now)?.range.upperBound
                == Swift.min(T.ms("07:00:00.000") + RunFold.maxRunMs, Self.now + TimingDraft.maxAheadMs))
    }

    /// `check`'s pause floor is the last pause end that parses, or the start: never a pause start.
    @Test func aPauseStartsFloorSkipsAPreviousPausesStart() {
        var d = T.draft()
        d.pauses = [
            .init(start: T.at("06:59:00"), end: ""),  // before the run, its end blank
            .init(start: T.at("07:01:00"), end: T.at("07:01:30")),
        ]
        #expect(d.nudgeRange(.pauseStart(1), now: Self.now)?.range.lowerBound == T.ms("07:00:00.000"))
    }
}

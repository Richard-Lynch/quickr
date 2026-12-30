import Foundation
import QuickrCore
import Testing

/// The live per-lap-type sums (`RunPresentation.lapSums`) and the hold pad's lap count
/// (`lapsToReach`).
@Suite struct RunLapSumsTests {
    static let timer = TopicTimer(
        steps: [],
        laps: [
            .init(key: "inhale", label: "Inhale"), .init(key: "hold", label: "Hold"), .init(key: "rest", label: "Rest"),
        ])

    static func lap(_ type: String?, from: Int, to: Int, pausedMs: Int = 0) -> RunSegment {
        RunSegment(
            kind: .lap, step: nil, label: type ?? "Lap", startedAt: from, endedAt: to, activeMs: to - from - pausedMs,
            pausedMs: pausedMs, lapType: type)
    }

    static func state(_ segments: [RunSegment], open: String?, openAt: Int, pauses: [RunPause] = []) -> RunState {
        RunState(
            status: .running, startedAt: 0, endedAt: nil,
            open: RunOpenSegment(
                index: segments.count, kind: .lap, step: nil, label: open ?? "Lap", startedAt: openAt, lapType: open),
            nextStep: nil, pausedSince: nil, segments: segments, skipped: [], pauses: pauses, effects: [:])
    }

    @Test func sumsClosedLapsAndTheOpenOneByTypeInTheTimersOrder() {
        let state = Self.state(
            [
                Self.lap("inhale", from: 0, to: 20_000), Self.lap("hold", from: 20_000, to: 25_000),
                Self.lap("rest", from: 25_000, to: 85_000),
            ], open: "inhale", openAt: 85_000)
        let sums = RunPresentation.lapSums(state, timer: Self.timer, now: 100_000)
        #expect(sums.map(\.key) == ["inhale", "hold", "rest"])
        #expect(sums.map(\.ms) == [35_000, 5_000, 60_000])
        #expect(sums.map(\.laps) == [2, 1, 1])
        #expect(sums.map(\.isCurrent) == [true, false, false])
        #expect(sums[0].label == "Inhale")
    }

    @Test func aTypeWithNoLapYetIsZeroAndPausedTimeIsLeftOut() {
        let state = Self.state(
            [Self.lap("inhale", from: 0, to: 30_000, pausedMs: 10_000)], open: "hold", openAt: 30_000,
            pauses: [RunPause(start: 5_000, end: 15_000), RunPause(start: 32_000, end: 36_000)])
        let sums = RunPresentation.lapSums(state, timer: Self.timer, now: 40_000)
        #expect(sums.map(\.ms) == [20_000, 6_000, 0])
        #expect(sums.map(\.laps) == [1, 1, 0])
    }

    @Test func untypedLapsAreNotCountedAndAnUnknownTypeIsListedLastUnderItsKey() {
        let state = Self.state(
            [Self.lap(nil, from: 0, to: 10_000), Self.lap("exhale", from: 10_000, to: 14_000)], open: nil,
            openAt: 14_000)
        let sums = RunPresentation.lapSums(state, timer: Self.timer, now: 20_000)
        #expect(sums.map(\.key) == ["inhale", "hold", "rest", "exhale"])
        #expect(sums.map(\.ms) == [0, 0, 0, 4_000])
        #expect(sums.last?.label == "exhale")
        #expect(RunPresentation.lapSums(state, timer: nil, now: 20_000).map(\.key) == ["exhale"])
    }

    /// run-epic.md §1.4: a lap flagged bad data is left out of its type's sum (and so of the
    /// target's progress); its type keeps its row.
    @Test func testExcludedLapIsLeftOut() {
        var stuck = Self.lap("inhale", from: 20_000, to: 320_000)
        stuck.excluded = true
        var state = Self.state(
            [Self.lap("inhale", from: 0, to: 20_000), stuck, Self.lap("hold", from: 320_000, to: 325_000)],
            open: "inhale", openAt: 325_000)
        var sums = RunPresentation.lapSums(state, timer: Self.timer, now: 330_000)
        #expect(sums.map(\.ms) == [25_000, 5_000, 0])
        #expect(sums.map(\.laps) == [2, 1, 0])
        // The open lap flagged: out of the sum, still the current type.
        state.open?.excluded = true
        sums = RunPresentation.lapSums(state, timer: Self.timer, now: 330_000)
        #expect(sums.map(\.ms) == [20_000, 5_000, 0])
        #expect(sums.map(\.isCurrent) == [true, false, false])
    }

    @Test func nothingForARunWithNoLapTypes() {
        let state = Self.state([Self.lap(nil, from: 0, to: 10_000)], open: nil, openAt: 10_000)
        #expect(RunPresentation.lapSums(state, timer: TopicTimer(steps: []), now: 20_000).isEmpty)
    }

    @Test func lapsToReachCountsForwardThroughTheRotation() {
        #expect(RunPresentation.lapsToReach("hold", from: "inhale", timer: Self.timer) == 1)
        #expect(RunPresentation.lapsToReach("rest", from: "inhale", timer: Self.timer) == 2)
        #expect(RunPresentation.lapsToReach("inhale", from: "rest", timer: Self.timer) == 1)
        #expect(RunPresentation.lapsToReach("inhale", from: "hold", timer: Self.timer) == 2)
        #expect(RunPresentation.lapsToReach("rest", from: "rest", timer: Self.timer) == 0)
        #expect(RunPresentation.lapsToReach("exhale", from: "rest", timer: Self.timer) == nil)
        #expect(RunPresentation.lapsToReach("rest", from: nil, timer: Self.timer) == nil)
        #expect(RunPresentation.lapsToReach("rest", from: "rest", timer: nil) == nil)
    }
}

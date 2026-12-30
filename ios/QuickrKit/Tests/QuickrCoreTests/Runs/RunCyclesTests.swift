import QuickrCore
import Testing

/// Cycles (docs/specs/run-epic.md §1.6): derived from the lap segments and the timer's first lap
/// type. The shared vectors (`run-cycle-vectors.json`) come with the fold's port.
struct RunCyclesTests {
    static let smoke = TopicTimer(
        steps: [],
        laps: ["inhale", "hold", "exhale", "rest"].map { TopicTimer.LapType(key: $0, label: $0.capitalized) })

    static func lap(_ type: String?, _ n: Int) -> RunSegment {
        RunSegment(
            kind: .lap, step: nil, label: type ?? "Lap", startedAt: n * 1000, endedAt: (n + 1) * 1000, activeMs: 1000,
            pausedMs: 0, lapType: type)
    }

    static func laps(_ types: [String]) -> [RunSegment] { types.enumerated().map { lap($1, $0) } }

    @Test func aCycleStartsAtEveryLapOfTheFirstType() {
        let segments = Self.laps(["inhale", "rest", "inhale", "hold", "exhale", "rest"])
        let cycles = RunCycles.cycles(segments, timer: Self.smoke)
        #expect(cycles.map(\.index) == [1, 2])
        #expect(cycles.map(\.segments) == [0..<2, 2..<6])
    }

    @Test func twoFirstTypesInARowAreTwoCycles() {
        #expect(RunCycles.cycles(Self.laps(["inhale", "inhale"]), timer: Self.smoke).count == 2)
    }

    @Test func theFirstLapStartsACycleWhateverItsType() {
        let cycles = RunCycles.cycles(Self.laps(["hold", "rest", "inhale"]), timer: Self.smoke)
        #expect(cycles.map(\.segments) == [0..<2, 2..<3])
    }

    @Test func stepsBelongToNoCycle() {
        let step = RunSegment(
            kind: .step, step: "warm", label: "Warm up", startedAt: 0, endedAt: 1000, activeMs: 1000, pausedMs: 0)
        let cycles = RunCycles.cycles([step] + Self.laps(["inhale", "rest"]), timer: Self.smoke)
        #expect(cycles.map(\.segments) == [1..<3])
    }

    @Test func fewerThanTwoLapTypesHaveNoCycles() {
        let one = TopicTimer(steps: [], laps: [TopicTimer.LapType(key: "rest", label: "Rest")])
        #expect(RunCycles.cycles(Self.laps(["rest", "rest"]), timer: one).isEmpty)
        #expect(RunCycles.cycles(Self.laps(["rest"]), timer: nil).isEmpty)
    }

    @Test func theOpenLapsCycle() {
        func state(_ closed: [String], open: String?) -> RunState {
            RunState(
                status: .running, startedAt: 0, endedAt: nil,
                open: open.map {
                    RunOpenSegment(index: closed.count, kind: .lap, step: nil, label: $0, startedAt: 0, lapType: $0)
                }, nextStep: nil, pausedSince: nil, segments: Self.laps(closed), skipped: [], pauses: [], effects: [:])
        }
        #expect(RunCycles.current(state([], open: "inhale"), timer: Self.smoke) == 1)
        #expect(RunCycles.current(state(["inhale"], open: "hold"), timer: Self.smoke) == 1)
        #expect(RunCycles.current(state(["inhale", "rest"], open: "inhale"), timer: Self.smoke) == 2)
        #expect(RunCycles.current(state(["inhale"], open: nil), timer: Self.smoke) == nil)
    }
}

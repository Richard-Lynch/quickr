import Foundation
import QuickrCore
import Testing

/// lap-move.md §4.2, §4.3 (B5): what Move offers. The live table's boundary sheet (`RunBoundary`:
/// which rows open it, with Move and/or Remove), the entry detail's per-row Move…
/// (`EntryTimingModel.move`: Remove's rules, "Connect to move times." without the events, the
/// pause row's start/end choice), and the sheet's preview line.
@Suite struct RunMoveUITests {
    typealias T = RunMoveTargetTests
    static let utc = TimeZone(identifier: "UTC")!
    static let morning = TopicTimer(steps: [
        .init(key: "shower", label: "Shower"), .init(key: "dress", label: "Dress"),
        .init(key: "teeth", label: "Teeth"),
    ])

    static func live(_ events: [RunEvent], timer: TopicTimer = T.stopwatch) throws -> [String: RunBoundary] {
        let all = [T.start] + events
        let state = try RunFold.fold(runId: T.runId, timer: timer, events: all)
        let targets = try RunFold.moveTargets(runId: T.runId, timer: timer, events: all)
        return RunBoundary.boundaries(state, steps: timer.steps, events: all, targets: targets)
    }

    @Test("a stopwatch lapped twice: Lap 1 (the run's start) has no sheet; Lap 2 moves and removes")
    func stopwatchRows() throws {
        let rows = try Self.live([T.e(1, .lap, 60, seg: 0), T.e(2, .lap, 90, seg: 1)])
        #expect(rows["lap.1"] == nil, "the run's start: nothing to move or remove")
        let lap2 = try #require(rows["lap.2"])
        #expect(lap2.index == 1 && !lap2.isOpen)
        #expect(lap2.move?.target == T.id(1))
        #expect(lap2.removeTarget == T.id(1))
        #expect(lap2.title(timeZone: Self.utc) == "Lap 2 started at 08:01:00")
        #expect(lap2.moveTitle == "Move the start of Lap 2…")
        let lap3 = try #require(rows["lap.3"], "the open segment's row")
        #expect(lap3.isOpen)
        #expect(lap3.move?.target == T.id(2))
        #expect(lap3.removeTarget == T.id(2))
        #expect(lap3.moveTitle == "Started late? Move the start of Lap 3")
    }

    @Test("a step boundary moves but can't be removed; skipped and upcoming steps have no sheet")
    func stepRows() throws {
        let rows = try Self.live(
            [T.e(1, .next, 60, seg: 0), T.e(2, .skip, 70, seg: 1), T.e(3, .lap, 80, seg: 1)], timer: Self.morning)
        #expect(rows["shower"] == nil, "the first step opened with the run")
        let dress = try #require(rows["dress"])
        #expect(dress.move?.target == T.id(1))
        #expect(dress.removeTarget == nil, "a next boundary: no Remove")
        #expect(rows["teeth"] == nil, "skipped")
    }

    @Test("a queued move already shows in the boundary's instant")
    func movedBoundary() throws {
        let rows = try Self.live([
            T.e(1, .lap, 60, seg: 0), T.e(2, .lap, 90, seg: 1), T.e(3, .move, 95, target: 1, to: 50),
        ])
        #expect(rows["lap.2"]?.startedAt == T.s(50))
        #expect(rows["lap.2"]?.move?.at == T.s(50))
    }

    @Test("the preview: the segments either side at the picked instant, net of pauses")
    func preview() throws {
        let state = try RunFold.fold(
            runId: T.runId, timer: T.stopwatch,
            events: [T.start, T.e(1, .lap, 60, seg: 0), T.e(2, .lap, 90, seg: 1)])
        let line = RunMovePreview.boundary(
            index: 1, at: T.s(60), to: T.s(50), segments: state.segments, open: state.open, pauses: state.pauses,
            now: T.s(100))
        #expect(line == "Lap 1 0:50 · Lap 2 0:40")
        let pause = RunPause(start: T.s(52), end: T.s(56))
        let net = RunMovePreview.boundary(
            index: 1, at: T.s(60), to: T.s(50), segments: state.segments, open: state.open, pauses: [pause],
            now: T.s(100))
        #expect(net == "Lap 1 0:54 · Lap 2 0:36", "the 4 s pause moves with the segment, not as active time")
        #expect(
            RunMovePreview.pause(RunPause(start: T.s(10), end: T.s(30)), edge: .pauseStart(0), to: T.s(5))
                == "Pause 0:25")
        #expect(
            RunMovePreview.pause(RunPause(start: T.s(10), end: T.s(30)), edge: .pauseEnd(0), to: T.s(20))
                == "Pause 0:10")
    }

    // MARK: - The entry detail's Move…

    static func timing(edited: Bool = false, ids: Bool = true) -> Timing {
        Timing(
            startedAt: T.s(0), endedAt: T.s(120), activeMs: 100_000, pausedMs: 20_000, complete: true, edited: edited,
            segments: [
                RunSegment(
                    kind: .lap, step: nil, label: "Run 1", startedAt: T.s(0), endedAt: T.s(60), activeMs: 60_000,
                    pausedMs: 0, openedBy: nil),
                RunSegment(
                    kind: .lap, step: nil, label: "Rest 1", startedAt: T.s(60), endedAt: T.s(120), activeMs: 40_000,
                    pausedMs: 20_000, eventId: ids ? T.id(1) : nil, openedBy: .lap),
            ],
            skipped: [],
            pauses: [
                RunPause(
                    start: T.s(80), end: T.s(100), id: ids ? T.id(2) : nil, startId: ids ? T.id(2) : nil,
                    endId: ids ? T.id(3) : nil)
            ])
    }

    static let targets = [
        RunMoveTarget(target: T.id(1), edge: .segmentStart(1), at: T.s(60), lo: T.s(0), hi: T.s(80)),
        RunMoveTarget(target: T.id(2), edge: .pauseStart(0), at: T.s(80), lo: T.s(60), hi: T.s(100)),
        RunMoveTarget(target: T.id(3), edge: .pauseEnd(0), at: T.s(100), lo: T.s(80), hi: T.s(120)),
    ]

    @Test("segment rows: none on the first; Rest 1's Move names its window and id")
    func entrySegmentMove() throws {
        let timing = Self.timing()
        let rows = EntryTimingModel.rows(timing)
        #expect(EntryTimingModel.move(rows[0], in: timing, targets: Self.targets) == nil, "the run's start")
        let move = try #require(EntryTimingModel.move(rows[1], in: timing, targets: Self.targets))
        #expect(move.identifier == "entry.timing.move.1")
        #expect(move.enabled && move.hint == nil)
        #expect(move.label == "Move Rest 1")
        #expect(move.choices.map(\.target) == [Self.targets[0]])
        #expect(move.sheetTitle == "Move the start of Rest 1")
        let busy = EntryTimingModel.move(rows[1], in: timing, targets: Self.targets, busy: true)
        #expect(busy?.enabled == false)
        #expect(busy?.hint == "Move once the last change has synced.")
    }

    @Test("a pause row offers its movable edges: start and end, or only one")
    func entryPauseMove() throws {
        let timing = Self.timing()
        let pauseRow = EntryTimingModel.rows(timing)[2]
        let both = try #require(EntryTimingModel.move(pauseRow, in: timing, targets: Self.targets))
        #expect(both.identifier == "entry.timing.pause.move.0")
        #expect(both.choices.map(\.title) == ["Move start", "Move end"])
        let startOnly = try #require(EntryTimingModel.move(pauseRow, in: timing, targets: Array(Self.targets[0...1])))
        #expect(startOnly.choices.map(\.title) == ["Move start"])
        #expect(EntryTimingModel.move(pauseRow, in: timing, targets: [Self.targets[0]]) == nil, "no movable edge")
    }

    @Test("Remove's rules: none on an edited timing or without ids; disabled without the events")
    func entryMoveRules() throws {
        let edited = Self.timing(edited: true)
        #expect(EntryTimingModel.rows(edited).allSatisfy { EntryTimingModel.move($0, in: edited, targets: Self.targets) == nil })
        let legacy = Self.timing(ids: false)
        #expect(EntryTimingModel.rows(legacy).allSatisfy { EntryTimingModel.move($0, in: legacy, targets: Self.targets) == nil })
        let timing = Self.timing()
        let offline = try #require(EntryTimingModel.move(EntryTimingModel.rows(timing)[1], in: timing, targets: nil))
        #expect(!offline.enabled)
        #expect(offline.hint == "Connect to move times.")
        #expect(offline.choices.isEmpty)
        let gap = EntryTimingModel.move(EntryTimingModel.rows(timing)[1], in: timing, targets: [Self.targets[1]])
        #expect(gap == nil, "with the events, a boundary that isn't a target has no Move")
    }
}

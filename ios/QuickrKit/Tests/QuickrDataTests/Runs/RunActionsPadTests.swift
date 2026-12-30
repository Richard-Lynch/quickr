import Foundation
import GRDB
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// run-epic.md §2.9 (R7) and §3.2 (stream 2a): the hold pad's write path and the two-step tap,
/// through the real writer and outbox. The pad writes with no cooldown and starts none, in gesture
/// order with increasing stamps, and reports the first event that wasn't written; `prepare` fixes
/// a tap's id and stamp on touch-down and `commit` writes exactly those.
extension RunActionsTests {
    static let runRest = [
        TopicTimer.LapType(key: "run", label: "Run"), TopicTimer.LapType(key: "rest", label: "Rest"),
    ]

    /// `RunActions` over the real façade, every closure wired as `Writer(session:)` wires them.
    static func real(_ h: OutboxHarness, clock: Clock) -> RunActions {
        let writes = h.runs()
        let writer = RunActions.Writer(
            start: { topic, version in try await writes.start(topic: topic, version: version) },
            tap: { type, runId, target in try await writes.tap(type, runId: runId, target: target) },
            event: { type, runId, target, extras in
                try await writes.tap(
                    type, runId: runId, target: target, id: extras.id, stamp: extras.stamp, lapType: extras.lapType,
                    gap: extras.gap)
            },
            mark: { runId, at, label in try await writes.mark(runId: runId, at: at, label: label) },
            exclude: { runId, target, excluded in
                try await writes.exclude(runId: runId, target: target, excluded: excluded)
            },
            startCurrent: { topic in try await writes.startCurrent(topic: topic) })
        return RunActions(writer: { writer }, now: clock.now)
    }

    /// A lap-typed stopwatch started through `actions`, 100 ms into Start's cooldown.
    private func padRun(_ h: OutboxHarness, _ actions: RunActions, clock: Clock) async throws -> LocalRun {
        try h.timed(steps: [], laps: Self.runRest)
        let started = try #require(await actions.start(topic: h.ref, version: 1))
        clock.advance(.milliseconds(100))
        return try #require(try h.localRun(started.runId))
    }

    private func events(_ h: OutboxHarness) throws -> [RunEventInDTO] {
        try h.runItems.map { try h.payload($0).event }
    }

    @Test("run-epic §2.9 · R7: lap, lap, lap within 300 ms are all written, typed, with increasing stamps")
    func testPadSequenceInsideCooldownIsAllWritten() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        let first = await actions.pad([.lap(lapType: "rest", at: ms(0.1))], topic: h.ref, run: run)
        #expect(first == PadWriteResult(written: 1, failed: nil))
        clock.advance(.milliseconds(100))
        // Two crossings in one millisecond, from the run as rendered before any of them.
        let rest = await actions.pad(
            [.lap(lapType: "run", at: ms(0.1)), .lap(lapType: "rest", at: ms(0.3))], topic: h.ref, run: run)
        #expect(rest == PadWriteResult(written: 2, failed: nil))
        let sent = try events(h)
        #expect(sent.map(\.type) == ["start", "lap", "lap", "lap"], "three outbox items")
        #expect(sent.dropFirst().map(\.lapType) == ["rest", "run", "rest"])
        let ats = sent.compactMap { RunInstant.parse($0.at) }
        #expect(ats == [ms(0), ms(0.1), ms(0.1) + 1, ms(0.3)], "strictly increasing, even inside one millisecond")
        let after = try #require(try h.localRun(run.id))
        #expect(after.state.lapCount == 3)
        #expect(after.state.open?.label == "Rest 2")
        #expect(!actions.isBusy(h.topic.id))
    }

    @Test("run-epic §2.9 · the pad's press on an idle topic starts a run at the topic's current version")
    func padStartsTheRun() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: Self.runRest)
        let actions = Self.real(h, clock: Clock())
        let result = await actions.pad([.start, .lap(lapType: "rest", at: ms(0.2))], topic: h.ref, run: nil)
        #expect(result == PadWriteResult(written: 2, failed: nil))
        let sent = try events(h)
        #expect(sent.map(\.type) == ["start", "lap"])
        #expect(sent.first?.version == 1)
        #expect(try h.localRuns().single?.state.open?.lapType == "rest")
    }

    @Test("run-epic §2.9 · a slide while the start is still being written goes to the run it starts")
    func padCallDuringStartInheritsItsRun() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: Self.runRest)
        let actions = Self.real(h, clock: Clock())
        // Both calls are made before either has run: the second has no run to name.
        // (Main-actor tasks run in the order they were made.)
        let ref = h.ref
        let start = Task { await actions.pad([.start], topic: ref, run: nil) }
        let slide = Task { await actions.pad([.lap(lapType: "rest", at: ms(0.2))], topic: ref, run: nil) }
        let results = await [start.value, slide.value]
        #expect(results == [PadWriteResult(written: 1, failed: nil), PadWriteResult(written: 1, failed: nil)])
        let sent = try events(h)
        #expect(sent.map(\.type) == ["start", "lap"])
        #expect(try h.localRuns().single?.state.open?.lapType == "rest")
        // Once the chain has drained, a call with no run has none to inherit.
        let late = await actions.pad([.lap(lapType: "run", at: ms(0.4))], topic: h.ref, run: nil)
        #expect(late == PadWriteResult(written: 0, failed: .lap(lapType: "run", at: ms(0.4))))
    }

    @Test("run-epic §2.9 · review: a start that isn't written hands no earlier run on to the next pad call")
    func aFailedStartHandsNoRunOn() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let run = try await padRun(h, Self.real(h, clock: clock), clock: clock)
        // The same writer, but the pad's start isn't written (the topic isn't here).
        let writes = h.runs()
        let failing = RunActions(
            writer: {
                RunActions.Writer(
                    start: { topic, version in try await writes.start(topic: topic, version: version) },
                    tap: { type, runId, target in try await writes.tap(type, runId: runId, target: target) },
                    event: { type, runId, target, extras in
                        try await writes.tap(
                            type, runId: runId, target: target, id: extras.id, stamp: extras.stamp,
                            lapType: extras.lapType, gap: extras.gap)
                    },
                    startCurrent: { _ in nil })
            }, now: clock.now)
        let ref = h.ref
        let lap = PadEvent.lap(lapType: "rest", at: ms(0.2))
        let start = Task { await failing.pad([.start, lap], topic: ref, run: run) }
        let slide = Task { await failing.pad([lap], topic: ref, run: nil) }
        #expect(await start.value == PadWriteResult(written: 0, failed: .start))
        #expect(await slide.value == PadWriteResult(written: 0, failed: lap), "no run: not the one before the start")
        #expect(try events(h).map(\.type) == ["start"], "nothing reached the earlier run")
    }

    @Test("run-epic §2.9 · a re-press right after a lift: the remove of the lap just written is written too")
    func testPadRemoveRightAfterItsLapIsWritten() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        _ = await actions.pad([.lap(lapType: "rest", at: ms(0.1))], topic: h.ref, run: run)
        let lap = try #require(try h.runItems.last).id.lowercased()
        clock.advance(.milliseconds(50))
        let undone = await actions.pad([.remove(target: lap, at: ms(0.15))], topic: h.ref, run: run)
        #expect(undone == PadWriteResult(written: 1, failed: nil))
        let sent = try events(h)
        #expect(sent.map(\.type) == ["start", "lap", "remove"])
        #expect(sent.last?.target == lap)
        let after = try #require(try h.localRun(run.id))
        #expect(after.state.effects[lap] == .void(.deleted))
        #expect(after.state.open?.index == 0, "the same stage as before the lift, unbroken")
    }

    @Test("run-epic §2.9 · the pad starts no cooldown: a button tap right after it is taken")
    func testPadDoesNotStartTheButtonCooldown() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        clock.advance(.milliseconds(500))  // past Start's own cooldown
        let pad = await actions.pad([.lap(lapType: "rest", at: ms(0.6))], topic: h.ref, run: run)
        #expect(pad.written == 1)
        let after = try #require(try h.localRun(run.id))
        let button: OutboxEnqueueResult? = await actions.tap(.lap, run: after, expect: RunTapExpect(after))
        #expect(button != nil, "not cooled down by the pad")
        #expect(try events(h).map(\.type) == ["start", "lap", "lap"])
    }

    @Test("run-epic §2.9 · the pad stops at the first event that wasn't written and reports it")
    func testPadWriteFailureIsReported() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        let stranger = PadEvent.remove(target: UUID().wireString, at: ms(0.2))
        let result = await actions.pad(
            [.lap(lapType: "rest", at: ms(0.1)), stranger, .lap(lapType: "run", at: ms(0.3))], topic: h.ref, run: run)
        #expect(result == PadWriteResult(written: 1, failed: stranger), "nothing after the failure is written")
        #expect(try events(h).map(\.type) == ["start", "lap"])

        // A write that throws is reported the same way, and kept as the last failure.
        struct Down: Error {}
        let writes = h.runs()
        let broken = RunActions(
            writer: {
                RunActions.Writer(
                    start: { topic, version in try await writes.start(topic: topic, version: version) },
                    tap: { type, runId, target in try await writes.tap(type, runId: runId, target: target) },
                    event: { _, _, _, _ in throw Down() })
            }, now: clock.now)
        let lap = PadEvent.lap(lapType: "run", at: ms(0.4))
        let failed = await broken.pad([lap], topic: h.ref, run: run)
        #expect(failed == PadWriteResult(written: 0, failed: lap))
        #expect(broken.lastFailure != nil)
        #expect(!broken.isBusy(h.topic.id))

        // A writer built for plain taps only refuses a typed lap rather than rotating it.
        let plain = RunActions(
            writer: {
                RunActions.Writer(
                    start: { topic, version in try await writes.start(topic: topic, version: version) },
                    tap: { type, runId, target in try await writes.tap(type, runId: runId, target: target) })
            }, now: clock.now)
        #expect(await plain.pad([lap], topic: h.ref, run: run) == PadWriteResult(written: 0, failed: lap))
    }

    @Test("run-epic §3.2 · prepare fixes the id, the stamp and the folded state; commit writes exactly those")
    func testPrepareThenCommitUsesOneIdAndStamp() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        #expect(actions.prepare(.lap, run: run) == nil, "inside Start's cooldown")
        clock.advance(.milliseconds(500))
        actions.serverNow = { ms(60) }
        let prepared = try #require(actions.prepare(.lap, run: run, lapType: "run"))
        #expect(prepared.at == ms(60))
        #expect(prepared.type == .lap)
        #expect(prepared.runId == run.id)
        #expect(prepared.lapType == "run")
        #expect(prepared.state.open?.lapType == "run", "the tap is folded in before anything is awaited")
        #expect(prepared.state.open?.startedAt == ms(60))
        #expect(prepared.state.lapCount == 1)
        #expect(try h.runItems.count == 1, "nothing is written yet")
        #expect(actions.prepare(.lap, run: run) == nil, "prepare started the cooldown")
        #expect(actions.prepare(.reopen, run: run) == nil, "not a tap prepare folds")

        // The write lands later; the event keeps the touch-down's id and stamp.
        h.wall.advance(by: 65)
        let item = try RunMoveTests.appended(await actions.commit(prepared))
        #expect(item.id.lowercased() == prepared.id.lowercased())
        #expect(try h.at(item) == prepared.at)
        #expect(try h.payload(item).event.lapType == "run")
        let after = try #require(try h.localRun(run.id))
        #expect(after.state == prepared.state, "the view's fold is the state prepare showed")
    }

    @Test("run-epic §1.2–§1.6 · lap with a type, mark, exclude and Carry on go through the writer")
    func epicActionsWrite() async throws {
        let h = try OutboxHarness()
        let clock = Clock()
        let actions = Self.real(h, clock: clock)
        let run = try await padRun(h, actions, clock: clock)
        clock.advance(.milliseconds(500))
        h.wall.advance(by: 60)
        let lap = try RunMoveTests.appended(await actions.lap(run: run, lapType: "run", expect: RunTapExpect(run)))
        #expect(try h.payload(lap).event.lapType == "run")
        // Neither a mark nor an exclude is cooled down.
        let mark = try RunMoveTests.appended(await actions.mark(run: run, label: "Kettle"))
        #expect(try h.payload(mark).event.type == "mark")
        let flag = try RunMoveTests.appended(
            await actions.exclude(runId: run.id, topicId: h.topic.id, target: lap.id, excluded: true))
        #expect(try h.payload(flag).event.excluded == true)
        clock.advance(.milliseconds(500))
        let now = try #require(try h.localRun(run.id))
        #expect(await actions.stop(run: now, topicName: "T", expect: RunTapExpect(now)) != nil)
        clock.advance(.milliseconds(500))
        h.wall.advance(by: 30)
        let carryOn = try RunMoveTests.appended(
            await actions.reopen(runId: run.id, topicId: h.topic.id, gap: .active))
        #expect(try h.payload(carryOn).event.gap == "active")
        #expect(try h.localRun(run.id)?.state.pauses.isEmpty == true)
    }
}

/// run-epic.md §2.9 (the spec's `RunOutboxTests.testPadRemoveWaitsForItsQueuedLap`).
extension RunOutboxTests {
    @MainActor
    @Test("run-epic §2.9 · a pad remove waits in the outbox for the queued lap it names")
    func testPadRemoveWaitsForItsQueuedLap() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: RunActionsTests.runRest)
        let runId = try await h.start()
        _ = try await h.outbox().flushNow()
        let actions = RunActionsTests.real(h, clock: RunActionsTests.Clock())
        let run = try #require(try h.localRun(runId))
        _ = await actions.pad([.lap(lapType: "rest", at: ms(1))], topic: h.ref, run: run)
        let lap = try #require(try h.runItems.last).id.lowercased()
        let undone = await actions.pad([.remove(target: lap, at: ms(1.2))], topic: h.ref, run: run)
        #expect(undone.written == 1)
        let remove = try #require(try h.runItems.last).id.lowercased()

        h.server.inject(
            where: { Self.isEvent($0) && Self.type($0) == "lap" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        let first = h.server.requests.filter(Self.isEvent).compactMap(Self.type)
        #expect(first == ["start", "lap"], "the remove waits for its lap")
        _ = try await h.outbox().flushNow()
        let second = h.server.requests.filter(Self.isEvent).compactMap(Self.type)
        #expect(second == ["start", "lap", "lap", "remove"])
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[remove] == .applied)
        #expect(server.state.effects[lap] == .void(.deleted))
    }
}

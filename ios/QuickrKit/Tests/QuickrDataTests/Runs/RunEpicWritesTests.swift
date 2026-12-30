import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// run-epic.md §1.2–§1.4 (stream 2a): what `RunWrites` queues for the run epic's events. A lap
/// that names its type, a `mark` (now or backdated), and an `exclude`, which waits in the outbox
/// for the queued item its target names and works from an entry's timing too.
extension RunWritesTests {
    private static let runRest = [
        TopicTimer.LapType(key: "run", label: "Run"), TopicTimer.LapType(key: "rest", label: "Rest"),
    ]

    private func started(laps: [TopicTimer.LapType] = []) async throws -> (OutboxHarness, RunWrites, String) {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: laps)
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        return (h, writes, runId)
    }

    @Test("run-epic §1.2 · a lap that names its type carries lap_type; any other tap, and a plain lap, carry none")
    func testTypedLapCarriesLapType() async throws {
        let (h, writes, runId) = try await started(laps: Self.runRest)
        // The first segment is Run 1; rotation would open Rest next. The lap names Run instead.
        let typed = try RunMoveTests.appended(try await writes.lap(runId: runId, lapType: "run"))
        #expect(try h.payload(typed).event.lapType == "run")
        #expect(try typed.needsLevel == 4)
        let named = try #require(try h.localRun(runId))
        #expect(named.state.open?.lapType == "run")
        #expect(named.state.open?.label == "Run 2")

        h.wall.advance(by: 10)
        let plain = try RunMoveTests.appended(try await writes.lap(runId: runId))
        #expect(try h.payload(plain).event.lapType == nil)
        #expect(try plain.needsLevel == 1)
        #expect(try h.localRun(runId)?.state.open?.lapType == "rest")

        h.wall.advance(by: 10)
        let pause = try RunMoveTests.appended(try await writes.tap(.pause, runId: runId, lapType: "run"))
        #expect(try h.payload(pause).event.lapType == nil, "only a lap names a type")
    }

    @Test("run-epic §1.3 · a mark is one queued event: now, or backdated with a label; a remove may name it")
    func testMarkIsQueued() async throws {
        let (h, writes, runId) = try await started()
        let now = try RunMoveTests.appended(try await writes.mark(runId: runId))
        let event = try h.payload(now).event
        #expect(event.type == "mark")
        #expect(try h.at(now) == ms(60))
        #expect(event.label == nil)
        #expect(event.kind == nil, "kind isn't sent")
        #expect(event.seg == nil)
        #expect(try now.needsLevel == 4)

        h.wall.advance(by: 10)
        let back = try RunMoveTests.appended(try await writes.mark(runId: runId, at: ms(30), label: "Kettle on"))
        #expect(try h.at(back) == ms(30), "the marked instant")
        #expect(try h.payload(back).event.label == "Kettle on")
        let run = try #require(try h.localRun(runId))
        #expect(run.state.marks.map(\.at) == [ms(30), ms(60)])
        #expect(run.state.marks.map(\.label) == ["Kettle on", nil])
        #expect(run.state.open?.index == 0, "a mark opens nothing")

        // Out of range, or no run: nothing is queued.
        #expect(try await writes.mark(runId: runId, at: ms(0)) == nil, "not after the start")
        #expect(try await writes.mark(runId: runId, at: ms(500)) == nil, "in the future")
        #expect(try await writes.mark(runId: UUID().wireString) == nil)
        #expect(try h.runItems.count == 3)

        #expect(try await writes.remove(runId: runId, target: now.id) != nil)
        #expect(try h.localRun(runId)?.state.marks.map(\.at) == [ms(30)])
    }

    @Test("run-epic §1.4 · an exclude waits for the queued item its target names (else no_target for good)")
    func testExcludeWaitsForItsTarget() async throws {
        let (h, writes, runId) = try await started()
        _ = try await h.outbox().flushNow()
        let lap = try RunMoveTests.appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 10)
        let exclude = try RunMoveTests.appended(try await writes.exclude(runId: runId, target: lap, excluded: true))
        let event = try h.payload(exclude).event
        #expect(event.type == "exclude")
        #expect(event.target == lap)
        #expect(event.excluded == true)
        #expect(try exclude.needsLevel == 4)
        #expect(try h.localRun(runId)?.state.open?.excluded == true, "the local fold shows the flag at once")

        h.server.inject(
            where: { RunMoveTests.isEvent($0) && RunMoveTests.type($0) == "lap" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "lap"], "the exclude waits for its lap")
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "lap", "lap", "exclude"])
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[exclude.id.lowercased()] == .applied)
        #expect(server.state.open?.excluded == true)

        // The first segment is named by the run id; the flag can be cleared; a stranger isn't a target.
        #expect(try await writes.exclude(runId: runId, target: runId, excluded: true) != nil)
        #expect(try h.localRun(runId)?.state.segments.first?.excluded == true)
        #expect(try await writes.exclude(runId: runId, target: lap, excluded: false) != nil)
        #expect(try h.localRun(runId)?.state.open?.excluded == false)
        #expect(try await writes.exclude(runId: runId, target: UUID().wireString, excluded: true) == nil)
    }

    @Test("run-epic §1.4 · review F1: two excludes of one segment arrive in the order made, whatever is retried")
    func excludesOfOneTargetArriveInOrder() async throws {
        let (h, writes, runId) = try await started()
        let lap = try RunMoveTests.appended(try await writes.lap(runId: runId)).id.lowercased()
        _ = try await h.outbox().flushNow()
        h.wall.advance(by: 10)
        let on = try RunMoveTests.appended(try await writes.exclude(runId: runId, target: lap, excluded: true))
        let other = try RunMoveTests.appended(try await writes.exclude(runId: runId, target: runId, excluded: true))
        let off = try RunMoveTests.appended(try await writes.exclude(runId: runId, target: lap, excluded: false))
        #expect(try h.localRun(runId)?.state.open?.excluded == false, "the owner's last choice")
        h.server.inject(
            where: { RunMoveTests.isEvent($0) && RunMoveTests.type($0) == "exclude" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        #expect(
            RunMoveTests.types(h) == ["start", "lap", "exclude", "exclude"],
            "the first is retried; the other segment's goes; the second of the same segment waits")
        #expect(try h.item(on.id)?.state.isActive == true)
        #expect(try h.item(other.id) == nil)
        #expect(try h.item(off.id)?.attempts == 0)
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "lap", "exclude", "exclude", "exclude", "exclude"])
        let server = try #require(h.server.run(runId))
        #expect(server.events.suffix(2).map(\.event.id) == [on.id.lowercased(), off.id.lowercased()])
        #expect(server.state.open?.excluded == false, "the last one made wins")
        #expect(server.state.segments.first?.excluded == true)
    }

    /// The next `exclude` request is answered 503: its item stays queued and is retried.
    static func failNextExclude(_ h: OutboxHarness) {
        h.server.inject(
            where: { RunMoveTests.isEvent($0) && RunMoveTests.type($0) == "exclude" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
    }

    /// A run started here as `a` whose start merged into `b` (started on another device), with a
    /// lap and an exclude of it queued under `a` first. The exclude is still queued (it keeps
    /// being answered 503) when the run stops and closes here as `b`.
    static func closedWithExcludeUnderAlias(_ h: OutboxHarness) async throws -> (
        a: String, b: String, lap: String, exclude: OutboxItem
    ) {
        try h.timed(steps: [])
        let b = UUID()
        try await RunOutboxTests.startElsewhere(h, id: b, topicId: h.topic.id, at: -60)
        let writes = h.runs()
        let a = try await h.start(writes)
        h.wall.advance(by: 30)
        let lap = try RunMoveTests.appended(try await writes.lap(runId: a)).id.lowercased()
        h.wall.advance(by: 10)
        let exclude = try RunMoveTests.appended(try await writes.exclude(runId: a, target: lap, excluded: true))
        #expect(exclude.entityId == a, "queued under the id the run had here")
        failNextExclude(h)
        _ = try await h.outbox().flushNow()
        #expect(try h.localRun(a)?.id == b.wireString, "the start merged into the other device's run")
        h.wall.advance(by: 30)
        #expect(try await writes.stop(runId: a) != nil)
        failNextExclude(h)
        _ = try await h.outbox().flushNow()
        #expect(try h.localRun(b.wireString) == nil, "the run closed, as b")
        #expect(try h.runItems.map(\.id) == [exclude.id], "the exclude under a is still queued")
        return (a, b.wireString, lap, exclude)
    }

    @Test("run-epic §1.4 · review: an exclude queued under an alias still orders one made after the run closed")
    func excludesArriveInOrderAcrossAClosedRunsAlias() async throws {
        let h = try OutboxHarness()
        let (a, b, lap, on) = try await Self.closedWithExcludeUnderAlias(h)
        let kept = try h.read { db in
            try String.fetchOne(db, sql: "SELECT run_id FROM run_alias WHERE id = ?", arguments: [a])
        }
        #expect(kept == b, "the alias outlives the close while an item is queued under it")
        h.wall.advance(by: 20)
        let off = try RunMoveTests.appended(try await h.runs().exclude(runId: b, target: lap, excluded: false))
        #expect(off.entityId == b)
        Self.failNextExclude(h)
        _ = try await h.outbox().flushNow()
        #expect(try h.item(on.id)?.state.isActive == true)
        #expect(try h.item(off.id)?.attempts == 0, "the later one waits for the one queued under the alias")
        _ = try await h.outbox().flushNow()
        #expect(try h.runItems.isEmpty)
        let server = try #require(h.server.run(b))
        #expect(server.events.suffix(2).map(\.event.id) == [on.id.lowercased(), off.id.lowercased()])
    }

    @Test("run-epic §1.4 · an entry's exclude names a segment's event id or the run id; never on an edited timing")
    func excludeFromAnEntry() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h)
        let timing = try #require(entry.timing)
        let lap = try #require(timing.segments.last?.eventId)
        h.wall.advance(by: 20)
        let writes = h.runs()
        let first = try RunMoveTests.appended(try await writes.exclude(runId: runId, target: lap, excluded: true))
        #expect(try h.payload(first).runId == runId)
        #expect(try h.at(first) > timing.endedAt)
        #expect(try await writes.exclude(runId: runId, target: runId, excluded: true) != nil, "the first segment")
        #expect(try await writes.exclude(runId: runId, target: UUID().wireString, excluded: true) == nil)
        #expect(try h.localRun(runId) == nil, "an exclude projects no run")
        _ = try await h.outbox().flushNow()
        #expect(try h.runItems.isEmpty)

        // An edited timing: the server would void it `run_edited`; Edit times toggles the flag there.
        var edited = try #require(try h.view(entry.id)).entry
        edited.timing?.edited = true
        edited.revision += 1
        try h.applyPage(edited)
        #expect(try await writes.exclude(runId: runId, target: lap, excluded: true) == nil)
    }
}

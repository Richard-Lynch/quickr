import Foundation
import GRDB
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// lap-move.md §3.5, §5.2 (B3): `move` on iOS. Live, the queued move is folded into the local view
/// at once; it waits for the queued item its target names and for a pending reopen, and is never
/// coalesced. From an entry, Move reads the run's events from a cached getRun; the entry is
/// re-projected by a local fold v5 until the ack, and Edit times holds. Notices for its voids.
@Suite(.timeLimit(.minutes(2))) struct RunMoveTests {
    static func appended(_ result: OutboxEnqueueResult?) throws -> OutboxItem {
        guard case .appended(let item)? = result else {
            Issue.record("not appended: \(String(describing: result))")
            throw CancellationError()
        }
        return item
    }

    static func isEvent(_ request: HTTPRequest) -> Bool {
        request.method == .post && request.url.path().hasSuffix("/events")
    }

    static func type(_ request: HTTPRequest) -> String? { request.json?["type"] as? String }

    static func types(_ h: OutboxHarness) -> [String] { h.server.requests.filter(isEvent).compactMap(type) }

    /// The refusal `body` throws, or nil (recorded) when it doesn't.
    static func refusal(_ body: () async throws -> OutboxEnqueueResult) async -> RunMoveRefused? {
        do {
            let result = try await body()
            Issue.record("not refused: \(result)")
        } catch let refused as RunMoveRefused {
            return refused
        } catch {
            Issue.record("another error: \(error)")
        }
        return nil
    }

    /// A stopwatch run with laps at 60 s and 90 s, synced; the wall at 100 s.
    static func lapped(_ h: OutboxHarness) async throws -> (runId: String, lap1: String, lap2: String) {
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        let lap1 = try appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 30)
        let lap2 = try appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 10)
        _ = try await h.outbox().flushNow()
        return (runId, lap1, lap2)
    }

    static func loader(_ h: OutboxHarness) -> StatsLoader {
        let client = APIClient(baseURL: FakeServer.base, transport: h.server, identity: StaticServerIdentity(nil))
        return StatsLoader(store: h.store, client: client, requestSync: {}, now: { h.wall.now() })
    }

    // MARK: - Live

    @Test("B3 · live: the windows of the view's fold, and a move shows in the view at once, then on the server")
    func liveMove() async throws {
        let h = try OutboxHarness()
        let (runId, lap1, lap2) = try await Self.lapped(h)
        let run = try #require(try h.localRun(runId))
        let targets = run.moveTargets()
        let first = try #require(targets.target(for: .segmentStart(1)))
        #expect(first.target == lap1)
        #expect((first.lo, first.hi) == (ms(0), ms(90)))
        let open = try #require(targets.target(for: .segmentStart(2)))
        #expect(open.target == lap2)
        #expect((open.lo, open.hi) == (ms(60), ms(0) + RunFold.maxRunMs + 1), "the open lap's start: now, and 7 days")
        #expect(open.range(now: run.backdateNow(serverNow: ms(100))) == (ms(60) + 1)...ms(100))
        #expect(targets.target(id: runId)?.edge == .runStart, "fold v6: the run's start is a target (run-epic §1.5)")
        #expect(targets.target(for: .runEnd) == nil, "an open run has no stop to move")

        let item = try Self.appended(try await h.runs().move(runId: runId, target: lap1, to: ms(50)))
        let payload = try h.payload(item)
        #expect(payload.event.type == "move")
        #expect(payload.event.target == lap1)
        #expect(payload.event.to.flatMap(RunInstant.parse) == ms(50))
        #expect(try h.at(item) >= ms(100), "stamped like any tap: now")
        let moved = try #require(try h.localRun(runId))
        #expect(moved.state.segments.map(\.endedAt) == [ms(50), ms(90)], "the table updates at once")
        #expect(moved.state.segments[1].startedAt == ms(50))
        #expect(moved.state.effects[item.id.lowercased()] == .applied)
        #expect(moved.moveTargets().target(for: .segmentStart(1))?.at == ms(50))

        _ = try await h.outbox().flushNow()
        #expect(try h.runItems.isEmpty)
        let server = try #require(h.server.run(runId))
        #expect(server.state.segments.map(\.endedAt) == [ms(50), ms(90)])
        #expect(server.state.effects[item.id.lowercased()] == .applied)
    }

    @Test("B3 · live: a move outside its window, or of something that can't move, enqueues nothing")
    func liveRefusals() async throws {
        let h = try OutboxHarness()
        let (runId, lap1, _) = try await Self.lapped(h)
        let writes = h.runs()
        let late = await Self.refusal { try await writes.move(runId: runId, target: lap1, to: ms(90)) }
        #expect(late?.reason == .outOfRange, "strict: not onto the next lap")
        #expect(late?.range == (ms(0) + 1)...(ms(90) - 1))
        let early = await Self.refusal { try await writes.move(runId: runId, target: lap1, to: ms(0)) }
        #expect(early?.reason == .outOfRange, "strict: not onto the run's start")
        // Fold v6 (run-epic.md §1.5): the start can move, but not onto or past the first boundary.
        let start = await Self.refusal { try await writes.move(runId: runId, target: runId, to: ms(60)) }
        #expect(start?.reason == .outOfRange)
        let stranger = await Self.refusal {
            try await writes.move(runId: runId, target: UUID().wireString, to: ms(10))
        }
        #expect(stranger?.reason == .noTarget)
        #expect(try h.runItems.isEmpty)
    }

    @Test("B3 · live: a paused run's open pause start moves; its end appears once resumed")
    func livePauseEdges() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 30)
        let pause = try Self.appended(try await writes.pause(runId: runId)).id.lowercased()
        h.wall.advance(by: 20)
        var run = try #require(try h.localRun(runId))
        let start = try #require(run.moveTargets().target(for: .pauseStart(0)))
        #expect(start.target == pause)
        #expect((start.lo, start.hi) == (ms(0), ms(0) + RunFold.maxRunMs + 1))
        _ = try Self.appended(try await writes.move(runId: runId, target: pause, to: ms(20)))
        run = try #require(try h.localRun(runId))
        #expect(run.state.pausedSince == ms(20), "the clocks follow at once")
        let resume = try Self.appended(try await writes.resume(runId: runId)).id.lowercased()
        run = try #require(try h.localRun(runId))
        #expect(run.state.pauses.map(\.startId) == [pause])
        #expect(run.state.pauses.map(\.endId) == [resume])
        #expect(run.moveTargets().target(for: .pauseEnd(0))?.target == resume)
    }

    // MARK: - Outbox

    @Test("B3 · a move waits for the queued item its target names (else the server says no_target for good)")
    func moveWaitsForItsTarget() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        _ = try await h.outbox().flushNow()
        h.wall.advance(by: 60)
        let lap = try Self.appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 10)
        let move = try Self.appended(try await writes.move(runId: runId, target: lap, to: ms(50)))
        h.server.inject(
            where: { Self.isEvent($0) && Self.type($0) == "lap" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h) == ["start", "lap"], "the move waits for its lap")
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h) == ["start", "lap", "lap", "move"])
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[move.id.lowercased()] == .applied)
        #expect(server.state.segments.map(\.endedAt) == [ms(50)])
    }

    @Test("run-epic §1.5, §1.3 · a move takes the run's start, its terminal stop and a mark, live and from an entry")
    func moveAcceptsStartStopAndMark() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        let lap = try Self.appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 10)
        let mark = try Self.appended(try await writes.mark(runId: runId)).id.lowercased()
        h.wall.advance(by: 20)

        // Live: the start (its target is the run) and a mark; a lap boundary is still level 3.
        let live = try #require(try h.localRun(runId)).moveTargets()
        #expect(live.target(id: runId)?.edge == .runStart)
        #expect(live.target(id: mark)?.edge == .mark(mark))
        let start = try Self.appended(try await writes.move(runId: runId, target: runId, to: ms(-30)))
        #expect(try start.needsLevel == 4)
        let moved = try Self.appended(try await writes.move(runId: runId, target: mark, to: ms(65)))
        #expect(try moved.needsLevel == 4)
        #expect(try Self.appended(try await writes.move(runId: runId, target: lap, to: ms(50))).needsLevel == 3)
        var run = try #require(try h.localRun(runId))
        #expect(run.state.startedAt == ms(-30))
        #expect(run.state.marks.map(\.at) == [ms(65)])

        // Stopped, still in the view: the terminal stop.
        let stop = try Self.appended(try await writes.stop(runId: runId)).id.lowercased()
        h.wall.advance(by: 10)
        run = try #require(try h.localRun(runId))
        #expect(run.moveTargets().target(id: stop)?.edge == .runEnd)
        let end = try Self.appended(try await writes.move(runId: runId, target: stop, to: ms(85)))
        #expect(try end.needsLevel == 4)
        #expect(try h.localRun(runId)?.state.endedAt == ms(85))

        // From the entry, once the run is acked and gone from the view: the same three.
        _ = try await h.outbox().flushNow()
        #expect(try h.localRun(runId) == nil)
        let entryId = try #require(UUID(uuidString: runId))
        _ = await Self.loader(h).run(id: entryId, topicId: h.topic.id)
        h.wall.advance(by: 10)
        for (target, to) in [(runId, ms(-40)), (mark, ms(70)), (stop, ms(88))] {
            let item = try Self.appended(try await writes.move(runId: runId, target: target, to: to))
            #expect(try item.needsLevel == 4)
            #expect(try h.payload(item).runId == runId)
        }
        let timing = try #require(try h.view(entryId)?.entry.timing)
        #expect(timing.startedAt == ms(-40))
        #expect(timing.endedAt == ms(88))
        #expect(timing.marks.map(\.at) == [ms(70)])
    }

    @Test("B3 · a move waits for a pending reopen of its run")
    func moveWaitsForAPendingReopen() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [], requiresAnswers: true)
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        let lap = try Self.appended(try await writes.lap(runId: runId)).id.lowercased()
        h.wall.advance(by: 30)
        _ = try await writes.stop(runId: runId)
        _ = try await h.outbox().flushNow()
        #expect(try h.localRun(runId)?.status == .finishing, "the row stays: a finishing run")
        h.wall.advance(by: 10)
        _ = try Self.appended(try await writes.reopen(runId: runId))
        h.wall.advance(by: 10)
        let move = try Self.appended(try await writes.move(runId: runId, target: lap, to: ms(40)))
        h.server.inject(
            where: { Self.isEvent($0) && Self.type($0) == "reopen" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h) == ["start", "lap", "stop", "reopen"], "the move waits for the reopen")
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h) == ["start", "lap", "stop", "reopen", "reopen", "move"])
        let server = try #require(h.server.run(runId))
        #expect(server.status == .running)
        #expect(server.state.effects[move.id.lowercased()] == .applied)
        #expect(server.state.segments.first?.endedAt == ms(40))
    }

    @Test("B3 · no coalescing: two quick moves of one lap both go, in order; the second wins")
    func twoMovesBothGo() async throws {
        let h = try OutboxHarness()
        let (runId, lap1, _) = try await Self.lapped(h)
        let writes = h.runs()
        let first = try Self.appended(try await writes.move(runId: runId, target: lap1, to: ms(50)))
        let second = try Self.appended(try await writes.move(runId: runId, target: lap1, to: ms(45)))
        #expect(try h.runItems.map(\.id) == [first.id, second.id])
        #expect(try h.localRun(runId)?.state.segments.first?.endedAt == ms(45))
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h).suffix(2) == ["move", "move"])
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[first.id.lowercased()] == .applied)
        #expect(server.state.effects[second.id.lowercased()] == .applied)
        #expect(server.state.segments.first?.endedAt == ms(45))
    }

    @Test("B3 · Codex r1: a move waits for its run's earlier active move, so they arrive in the order made")
    func movesArriveInOrder() async throws {
        let h = try OutboxHarness()
        let (runId, lap1, lap2) = try await Self.lapped(h)
        let writes = h.runs()
        let first = try Self.appended(try await writes.move(runId: runId, target: lap2, to: ms(80)))
        let second = try Self.appended(try await writes.move(runId: runId, target: lap1, to: ms(75)))
        h.server.inject(
            where: { Self.isEvent($0) && Self.type($0) == "move" },
            .respond(header(FakeServer.problem(503, "unavailable"))))
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h).suffix(1) == ["move"], "the second waits while the first retries")
        _ = try await h.outbox().flushNow()
        #expect(Self.types(h).suffix(3) == ["move", "move", "move"])
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[first.id.lowercased()] == .applied)
        #expect(server.state.effects[second.id.lowercased()] == .applied, "judged after the first: inside (0, 80)")
        #expect(server.state.segments.map(\.endedAt) == [ms(75), ms(80)])
    }

    // MARK: - From an entry

    @Test("B3 · from an entry: no events → Connect to move times; getRun kept → windows; a move re-projects it pending")
    func fromAnEntry() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        #expect(try await h.store.entryMoveAvailability(entryId: runId) == .needsEvents)
        let missing = await Self.refusal { try await h.runs().move(runId: runId, target: lap, to: ms(50)) }
        #expect(missing?.reason == .needsEvents)
        #expect(EntryMoveAvailability.connectToMove == "Connect to move times.")

        let fetched = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        guard case .fresh = fetched else {
            Issue.record("not fetched: \(fetched)")
            return
        }
        let availability = try await h.store.entryMoveAvailability(entryId: runId)
        let target = try #require(availability.targets.target(for: .segmentStart(1)))
        #expect(target.target == lap.lowercased())
        #expect((target.lo, target.hi) == (ms(0), ms(90)), "bounded by the run's start and its stop")

        h.wall.advance(by: 30)
        _ = try Self.appended(try await h.runs().move(runId: runId, target: lap, to: ms(50)))
        let shown = try #require(try h.view(entry.id))
        #expect(shown.syncState == .pending, "the pending mark until the ack")
        #expect(shown.entry.revision == entry.revision)
        #expect(shown.entry.timing?.segments.map(\.endedAt) == [ms(50), ms(90)])
        #expect(shown.entry.timing?.segments.map(\.label) == ["Lap 1", "Lap 2"], "labels never change")
        #expect(shown.entry.timing?.edited == false)

        _ = try await h.outbox().flushNow()
        let acked = try #require(try h.view(entry.id))
        #expect(acked.syncState == .synced)
        #expect(acked.entry.revision == entry.revision + 1, "a late merge")
        #expect(acked.entry.timing?.segments.map(\.endedAt) == [ms(50), ms(90)])
        #expect(acked.entry.timing?.edited == false, "still resumable, still mergeable")
        // The ack's run replaced the cached one: Move stays available, from the new instant.
        let after = try await h.store.entryMoveAvailability(entryId: runId)
        #expect(after.targets.target(for: .segmentStart(1))?.at == ms(50))
    }

    @Test("B3 · from an entry: a cached run older than the entry (a move elsewhere) needs the events again")
    func staleCacheNeedsEvents() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        // The lap's boundary, and fold v6's start and stop (run-epic.md §1.5).
        #expect(
            try await h.store.entryMoveAvailability(entryId: runId).targets.map(\.edge).sorted { "\($0)" < "\($1)" }
                == [.runEnd, .runStart, .segmentStart(1)])
        // Another device moves the lap; this device pulls the entry.
        #expect(h.server.recordElsewhere(runId, .move, at: ms(200), target: lap, to: ms(70)) == 200)
        let moved = try #require(h.server.run(runId)?.entry)
        try h.applyPage(moved)
        #expect(try await h.store.entryMoveAvailability(entryId: runId) == .needsEvents)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        #expect(
            try await h.store.entryMoveAvailability(entryId: runId).targets.target(for: .segmentStart(1))?.at
                == ms(70))
    }

    @Test("B3 · from an entry: the store refuses a move outside the window; an edited timing has no Move")
    func entryRefusals() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        let late = await Self.refusal { try await h.runs().move(runId: runId, target: lap, to: ms(95)) }
        #expect(late?.reason == .outOfRange, "not past the stop")
        var edited = entry
        edited.timing?.edited = true
        edited.revision += 1
        try h.applyPage(edited)
        #expect(try await h.store.entryMoveAvailability(entryId: runId) == .unavailable)
        #expect(try h.runItems.isEmpty)
    }

    @Test("B3 · Codex r1: same instants, another history (a lap removed and re-tapped at its time) isn't fresh")
    func sameInstantsAnotherHistory() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        #expect(h.server.recordElsewhere(runId, .remove, at: ms(200), target: lap) == 200)
        #expect(h.server.recordElsewhere(runId, .lap, at: ms(60), seg: 0) == 200)
        let server = try #require(h.server.run(runId)?.entry)
        #expect(server.timing?.segments.map(\.endedAt) == entry.timing?.segments.map(\.endedAt), "same instants")
        #expect(server.timing?.segments[1].eventId != lap)
        try h.applyPage(server)
        #expect(try await h.store.entryMoveAvailability(entryId: runId) == .needsEvents)
    }

    @Test("B3 · Codex r1: an older getRun answer doesn't replace the newer copy an ack kept")
    func olderFetchKeepsTheNewerCache() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        let old = try #require(h.server.run(runId))
        let oldBody = try WireCoding.encoder().encode(RunDTO(old.domain))
        _ = try Self.appended(try await h.runs().move(runId: runId, target: lap, to: ms(50)))
        _ = try await h.outbox().flushNow()
        #expect(
            try await h.store.entryMoveAvailability(entryId: runId).targets.target(for: .segmentStart(1))?.at == ms(50))
        // A fetch that started before the ack answers the old revision.
        h.server.inject(
            where: { $0.method == .get && $0.url.path().contains("/runs/") },
            .respond(header(HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: oldBody))))
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        #expect(
            try await h.store.entryMoveAvailability(entryId: runId).targets.target(for: .segmentStart(1))?.at == ms(50))
    }

    @Test("B3 · Codex r1: a move queued before a reopen from the entry shows in the resuming run")
    func moveBeforeAReopenFromTheEntry() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        _ = await Self.loader(h).run(id: entry.id, topicId: h.topic.id)
        h.wall.advance(by: 10)
        _ = try Self.appended(try await h.runs().move(runId: runId, target: lap, to: ms(50)))
        _ = try Self.appended(try await h.runs().reopen(runId: runId))
        let resuming = try #require(try h.localRun(runId))
        #expect(resuming.resuming)
        #expect(resuming.state.segments.map(\.endedAt) == [ms(50)])
        #expect(resuming.state.open?.startedAt == ms(50))
        #expect(resuming.resumingOpenerId == lap.lowercased(), "the reopened segment's opener, for the alerts")
    }

    // MARK: - Notices

    @Test("B3 · notices: out_of_range says so; deleted is silent")
    func notices() async throws {
        let h = try OutboxHarness()
        let (runId, lap1, lap2) = try await Self.lapped(h)
        // Another device moves Lap 2's start to 65 s: this device's move of Lap 1's end to 70 s,
        // inside the window it saw (0 to 90 s), is outside the server's (0 to 65 s).
        #expect(h.server.recordElsewhere(runId, .move, at: ms(100), target: lap2, to: ms(65)) == 200)
        let move = try Self.appended(try await h.runs().move(runId: runId, target: lap1, to: ms(70)))
        let report = try await h.outbox().flushNow()
        let void = try #require(report.runVoids.single)
        #expect(void.eventId == move.id)
        #expect(void.reason == .outOfRange)
        let notice = try #require(try await h.store.runNotices.all().single)
        #expect(notice.text() == "Couldn’t move that time: \(h.topic.name)’s run changed.")
        #expect(try h.localRun(runId)?.state.segments.first?.endedAt == ms(60), "the old time returns")

        // A move of a lap another device removed: void deleted, no notice.
        #expect(h.server.recordElsewhere(runId, .remove, at: ms(120), target: lap2) == 200)
        _ = try Self.appended(try await h.runs().move(runId: runId, target: lap2, to: ms(80)))
        let silent = try await h.outbox().flushNow()
        #expect(silent.runVoids.isEmpty)
        #expect(try await h.store.runNotices.all().count == 1)
    }

    @Test("B3 · notice texts for a move: out_of_range and no_target; deleted silent")
    func noticeTexts() {
        #expect(
            RunNoticeText.text(topic: "Run", tap: .move, reason: .outOfRange, stoppedAt: nil)
                == "Couldn’t move that time: Run’s run changed.")
        #expect(
            RunNoticeText.text(topic: "Run", tap: .move, reason: .noTarget, stoppedAt: nil)
                == "Couldn’t move that: Run’s run changed.")
        #expect(RunNoticeText.text(topic: "Run", tap: .move, reason: .deleted, stoppedAt: nil) == nil)
        #expect(RunVoid.noticed.contains(.outOfRange))
        #expect(!RunVoid.noticed.contains(.deleted))
    }
}

/// lap-move.md §3.5 (B3): the entry detail's Move model (`EntryActionsModel`).
@Suite(.timeLimit(.minutes(2))) @MainActor struct EntryMoveModelTests {
    static func model(_ h: OutboxHarness, _ entry: Entry, load: Bool = true) throws -> EntryActionsModel {
        let writes = h.runs()
        let actions = RunActions(
            writer: {
                RunActions.Writer(
                    start: { topic, version in try await writes.start(topic: topic, version: version) },
                    tap: { type, runId, target in try await writes.tap(type, runId: runId, target: target) },
                    move: { runId, target, to in try await writes.move(runId: runId, target: target, to: to) })
            }, cooldown: .zero)
        let loader = RunMoveTests.loader(h)
        let fetch: @Sendable (UUID, UUID) async -> Bool = { id, topicId in
            if case .fresh = await loader.run(id: id, topicId: topicId) { return true }
            return false
        }
        let viewEntry = try #require(try h.view(entry.id))
        return EntryActionsModel(
            entry: viewEntry, store: h.store, refresh: nil, runActions: actions, loadRun: load ? fetch : nil)
    }

    @Test("B3 · Move needs the run's events; loadRunEvents fetches them; a queued move holds Edit times")
    func moveHoldsEditTimes() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (_, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let offline = try Self.model(h, entry, load: false)
        #expect(await offline.loadRunEvents() == false)
        #expect(offline.moveAvailability == .needsEvents, "Connect to move times.")

        let model = try Self.model(h, entry)
        try await model.readQueuedRemove()
        #expect(!model.holdsEditTimes)
        #expect(await model.loadRunEvents())
        let target = try #require(model.moveAvailability.targets.target(for: .segmentStart(1)))
        let outcome = await model.move(target, to: ms(50))
        guard case .enqueued = outcome else {
            Issue.record("not enqueued: \(outcome)")
            return
        }
        #expect(model.moveQueued && model.holdsEditTimes, "held at once")
        // A detail opened later reads it before it shows.
        let reopened = try Self.model(h, entry)
        try await reopened.readQueuedRemove()
        #expect(reopened.moveQueued && reopened.holdsEditTimes)
        #expect(reopened.entry.entry.timing?.segments.first?.endedAt == ms(50), "projected")
        #expect(reopened.isPending)

        let refused = await model.move(target, to: ms(95))
        #expect(refused == .refused(RunMoveRefused(.outOfRange, range: (ms(0) + 1)...(ms(90) - 1))))
    }

    @Test("B5 · moveAction: disabled without the events, enabled with them, by row; its id")
    func moveActionFollowsAvailability() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (_, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let model = try Self.model(h, entry)
        try await model.readQueuedRemove()
        let timing = try #require(model.entry.entry.timing)
        let rows = EntryTimingModel.rows(timing)
        #expect(model.moveAction(rows[0]) == nil, "the first segment: the run's start")
        if model.moveAvailability == .needsEvents {
            let offline = try #require(model.moveAction(rows[1]))
            #expect(!offline.enabled && offline.hint == EntryMoveAvailability.connectToMove)
        }
        #expect(await model.loadRunEvents())
        let move = try #require(model.moveAction(rows[1]))
        #expect(move.identifier == "entry.timing.move.1")
        #expect(move.enabled)
        #expect(move.choices.first?.target.edge == .segmentStart(1))
        // Once a move is queued the entry is pending: Move waits for the ack (§4.3).
        guard case .enqueued = await model.move(try #require(move.choices.first?.target), to: ms(50)) else {
            Issue.record("not enqueued")
            return
        }
        model.entryChanged(try #require(try h.view(entry.id)))
        #expect(model.isPending)
        #expect(model.moveAction(EntryTimingModel.rows(try #require(model.entry.entry.timing))[1])?.enabled == false)
    }

    @Test("B3 · an entry changed elsewhere (a move pulled) fetches the run's events again, once")
    func refetchesAfterAPull() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [60], stop: 90)
        let lap = try #require(entry.timing?.segments[1].eventId)
        let model = try Self.model(h, entry)
        #expect(await model.loadRunEvents())
        #expect(model.moveAvailability.targets.target(for: .segmentStart(1))?.at == ms(60))
        #expect(h.server.recordElsewhere(runId, .move, at: ms(200), target: lap, to: ms(70)) == 200)
        try h.applyPage(try #require(h.server.run(runId)?.entry))
        model.entryChanged(try #require(try h.view(entry.id)))
        try await eventually("refetched") {
            await MainActor.run { model.moveAvailability.targets.target(for: .segmentStart(1))?.at == ms(70) }
        }
    }
}

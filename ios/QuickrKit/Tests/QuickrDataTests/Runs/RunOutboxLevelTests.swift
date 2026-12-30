import Foundation
import GRDB
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// run-epic.md §1.9, "new client, old server": every outbox item carries the level it needs
/// (`OutboxItem.needsLevel`), an item above the server's reported level isn't sent, and neither is
/// anything queued after it for the same run or entry. Other items keep flowing, the local fold
/// already shows the held ones, and the queue drains in order once the server reports the level.
@Suite(.timeLimit(.minutes(5))) struct RunOutboxLevelTests {
    static func appended(_ result: OutboxEnqueueResult?) throws -> OutboxItem {
        try RunMoveTests.appended(result)
    }

    /// A stopwatch run whose start is acked, then the server known to be at level 3.
    private func behind() async throws -> (OutboxHarness, RunWrites, String) {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        _ = try await h.outbox().flushNow()
        try h.setSyncState("server_api_level = 3")
        h.wall.advance(by: 60)
        return (h, writes, runId)
    }

    @Test("run-epic §1.9 · a mark isn't sent to a level-3 server: it stays queued, and the local fold shows it")
    func testLevel4ItemIsHeldWhileServerIsBehind() async throws {
        let (h, writes, runId) = try await behind()
        let mark = try Self.appended(try await writes.mark(runId: runId))
        #expect(try mark.needsLevel == 4)
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start"], "the mark waits for the server update")
        let held = try #require(try h.item(mark.id))
        #expect(held.state == .pending)
        #expect(held.attempts == 0)
        let summary = try await h.outbox().summary()
        #expect(summary.waitingForServer == 1)
        #expect(summary.queued == 1)
        #expect(summary.nextWake == nil, "nothing to wake for: the level's arrival re-reads the queue")
        #expect(try h.localRun(runId)?.state.marks.count == 1)
    }

    @Test("run-epic §1.9 · an unknown server level holds nothing")
    func unknownLevelSends() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        _ = try await writes.mark(runId: runId)
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "mark"])
        #expect(try await h.outbox().summary().waitingForServer == 0)
    }

    @Test("run-epic §1.9 · everything queued after a held item for its run waits too; what came before, and others, go")
    func testHeldItemBlocksLaterItemsOfItsRun() async throws {
        let (h, writes, runId) = try await behind()
        _ = try await writes.lap(runId: runId)
        h.wall.advance(by: 10)
        let mark = try Self.appended(try await writes.mark(runId: runId))
        h.wall.advance(by: 10)
        let later = try Self.appended(try await writes.lap(runId: runId))
        #expect(try later.needsLevel == 1)
        let entry = try await h.log(h.outbox())
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "lap"], "the lap before the mark goes; the one after waits")
        #expect(h.server.entry(entry) != nil, "an entry of the topic doesn't wait")
        #expect(try h.item(mark.id)?.state == .pending)
        #expect(try h.item(later.id)?.state == .pending)
        #expect(try await h.outbox().summary().waitingForServer == 2)
        #expect(try h.localRun(runId)?.state.lapCount == 2, "the local fold already shows both laps")
    }

    @Test("run-epic §1.9 · once the server reports level 4 the queue drains in order")
    func testQueueDrainsWhenServerReportsLevel() async throws {
        let (h, writes, runId) = try await behind()
        let mark = try Self.appended(try await writes.mark(runId: runId, label: "Kettle"))
        h.wall.advance(by: 10)
        _ = try await writes.lap(runId: runId)
        h.wall.advance(by: 10)
        _ = try await writes.stop(runId: runId)
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start"])

        try h.setSyncState("server_api_level = 4")
        _ = try await h.outbox().flushNow()
        #expect(RunMoveTests.types(h) == ["start", "mark", "lap", "stop"])
        #expect(try h.runItems.isEmpty)
        #expect(try await h.outbox().summary().waitingForServer == 0)
        let server = try #require(h.server.run(runId))
        #expect(server.state.effects[mark.id.lowercased()] == .applied)
        #expect(server.state.marks.map(\.label) == ["Kettle"])
    }

    @Test("run-epic §1.9 · the level each shape needs: 4 for the run epic's, 3 for any other move, else 1")
    func levels() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: [TopicTimer.LapType(key: "run", label: "Run")])
        let writes = h.runs()
        let runId = try await h.start(writes)
        #expect(try #require(try h.item(runId)).needsLevel == 1)
        h.wall.advance(by: 60)
        let plain = try Self.appended(try await writes.lap(runId: runId))
        #expect(try plain.needsLevel == 1)
        let typed = try Self.appended(try await writes.lap(runId: runId, lapType: "run"))
        #expect(try typed.needsLevel == 4)
        let exclude = try Self.appended(try await writes.exclude(runId: runId, target: plain.id, excluded: true))
        #expect(try exclude.needsLevel == 4)
        h.wall.advance(by: 30)
        let move = try Self.appended(try await writes.move(runId: runId, target: plain.id, to: ms(50)))
        #expect(try move.needsLevel == 3)
        let stop = try Self.appended(try await writes.stop(runId: runId))
        #expect(try stop.needsLevel == 1)
        h.wall.advance(by: 30)
        let resume = try Self.appended(try await writes.reopen(runId: runId))
        #expect(try resume.needsLevel == 1)
        #expect(try h.payload(resume).event.gap == nil)
        _ = try await writes.stop(runId: runId)
        h.wall.advance(by: 30)
        let carryOn = try Self.appended(try await writes.reopen(runId: runId, gap: .active))
        #expect(try carryOn.needsLevel == 4)
        #expect(try h.payload(carryOn).event.gap == "active")
    }

    // MARK: - The entry's flag (run-epic.md §1.4)

    @Test("run-epic §1.4 · the entry's flag goes through the entry outbox, shows at once, and waits for level 4")
    func entryFlagIsQueuedAndHeld() async throws {
        let h = try OutboxHarness()
        let entry = try h.seedEntry()
        try h.setSyncState("server_api_level = 3")
        let outbox = h.outbox()
        let actions = EntryActions(store: h.store, outbox: outbox)
        let queued = try #require(await actions.setExcluded(true, entryId: entry.id))
        guard case .appended(let item) = queued else {
            Issue.record("not appended: \(queued)")
            return
        }
        #expect(item.kind == .entryUpdate)
        #expect(try item.needsLevel == 4)
        guard case .entryUpdate(_, _, let patch) = try item.payload() else {
            Issue.record("not an entry update")
            return
        }
        #expect(patch == EntryUpdateDTO(excluded: true), "only the flag")
        #expect(try h.view(entry.id)?.entry.excluded == true, "the overlay shows it while queued")

        // It coalesces like any entry update, and the merged item still needs level 4.
        let merged = try await outbox.updateEntry(
            id: entry.id, topicId: h.topic.id, patch: h.patch(notes: "tired"), origin: .app)
        guard case .merged(let one) = merged else {
            Issue.record("not merged: \(merged)")
            return
        }
        #expect(try one.needsLevel == 4)
        #expect(try h.items.count == 1)

        let before = h.server.requests.count
        _ = try await outbox.flushNow()
        #expect(h.server.requests.count == before, "nothing is sent to a level-3 server")
        #expect(try await outbox.summary().waitingForServer == 1)

        try h.setSyncState("server_api_level = 4")
        _ = try await outbox.flushNow()
        let sent = try #require(h.server.requests.last?.json)
        #expect(sent["excluded"] as? Bool == true)
        #expect(sent["notes"] as? String == "tired")
        #expect(try h.items.isEmpty)

        // An entry that isn't here: nothing is enqueued.
        #expect(await actions.setExcluded(true, entryId: UUID()) == nil)
    }
}

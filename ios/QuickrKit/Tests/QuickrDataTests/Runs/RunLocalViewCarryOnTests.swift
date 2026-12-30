import Foundation
import GRDB
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// run-epic.md §1.6 (stream 2a; the spec's `RunLocalViewReopenTests` and `ResumableRunTests`
/// names): Carry on from an entry whose run isn't here. A queued reopen with `gap: "active"`
/// projects the run with no gap pause; without `gap` it still synthesises one. And the offer:
/// after an automatic end it lasts seven days from the run's start, not 15 minutes from the stop.
extension RunLocalViewTests {
    /// `entry` as the feed would bring it after an automatic end: `timing.auto_ended`, and the
    /// segment the automatic stop closed excluded.
    @discardableResult
    static func autoEnded(_ h: OutboxHarness, _ entry: Entry) throws -> Entry {
        var entry = entry
        entry.timing?.autoEnded = true
        if let last = entry.timing?.segments.indices.last { entry.timing?.segments[last].excluded = true }
        entry.revision += 1
        try h.applyPage(entry)
        let stored = try #require(try h.view(entry.id)).entry
        #expect(stored.timing?.autoEnded == true)
        #expect(stored.timing?.segments.last?.excluded == true)
        return stored
    }

    @Test("run-epic §1.6 · Carry on from an entry: no gap pause, the last lap open from its start, the flag gone")
    func testEntryOnlyCarryOnSynthesisesNoGapPause() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, synced) = try await Self.stoppedAndSynced(h)
        let entry = try Self.autoEnded(h, synced)
        let terminal = try #require(entry.timing?.terminalId)
        h.wall.advance(by: 3600)
        let reopen = try Self.appended(try await h.runs().reopen(runId: runId, gap: .active))
        #expect(try h.payload(reopen).event.gap == "active")
        #expect(try h.payload(reopen).event.target == terminal)
        #expect(try reopen.needsLevel == 4)
        let at = try h.at(reopen)

        let run = try #require(try h.localRun(runId))
        #expect(run.resuming)
        #expect(run.status == .running)
        #expect(run.state.pauses.isEmpty, "no gap pause: the time since the stop is the lap's own")
        let open = try #require(run.state.open)
        #expect(open.index == 1)
        #expect(open.startedAt == ms(60), "the last segment, open again from its original start")
        #expect(!open.excluded, "the flag the automatic stop gave it is gone")
        #expect(!run.state.autoEnded)
        #expect(run.state.lastActivityAt == at)
        #expect(run.state.terminalId == nil)
        #expect(RunPresentation.activeMs(run.state, now: at) == at - ms(0), "every millisecond is active")
        #expect(try h.viewEntries().isEmpty, "the entry is hidden while its run is open")

        // The ack's run agrees: nothing jumps.
        _ = try await h.outbox().flushNow()
        let acked = try #require(try h.localRun(runId))
        #expect(!acked.resuming)
        #expect(acked.state.pauses.isEmpty)
        #expect(acked.state.open?.startedAt == ms(60))
    }

    @Test("run-epic §1.6 · review F5: Carry on over a stop that ended the owner's pause leaves that pause open")
    func entryOnlyCarryOnKeepsAStopEndedPauseOpen() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, synced) = try await Self.stoppedAndSynced(h)
        // A pause made offline at 0:70 that reached the server after the automatic stop at 0:90:
        // the stop ended it (no resume), and an earlier one the owner resumed.
        var entry = synced
        let resumed = RunPause(start: ms(10), end: ms(20), id: "p1", startId: "p1", endId: "r1")
        let late = RunPause(start: ms(70), end: ms(90), id: "p2", startId: "p2", endId: nil)
        entry.timing?.pauses = [resumed, late]
        try Self.autoEnded(h, entry)
        h.wall.advance(by: 3600)
        let reopen = try Self.appended(try await h.runs().reopen(runId: runId, gap: .active))
        let at = try h.at(reopen)

        let run = try #require(try h.localRun(runId))
        #expect(run.resuming)
        #expect(run.status == .paused, "as the server's fold: the stop no longer ends the pause")
        #expect(run.state.pausedSince == ms(70))
        #expect(run.state.pauses == [resumed], "the resumed pause stays closed; no gap pause")
        #expect(run.state.open?.startedAt == ms(60))
        #expect(RunPresentation.activeMs(run.state, now: at) == ms(70) - ms(0) - 10_000, "the time away isn't active")
    }

    @Test("run-epic §1.6 · a reopen without gap from an entry still synthesises the gap pause")
    func testEntryOnlyResumeStillSynthesisesGapPause() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, synced) = try await Self.stoppedAndSynced(h)
        let entry = try Self.autoEnded(h, synced)
        let terminal = try #require(entry.timing?.terminalId)
        h.wall.advance(by: 20)
        let reopen = try Self.appended(try await h.runs().reopen(runId: runId))
        #expect(try h.payload(reopen).event.gap == nil)
        #expect(try reopen.needsLevel == 1)
        let run = try #require(try h.localRun(runId))
        #expect(run.resuming)
        #expect(run.state.pauses == [RunPause(start: ms(90), end: ms(110), id: terminal)])
        #expect(run.state.open?.startedAt == ms(60))
        #expect(run.state.open?.excluded == false, "reopened: no automatic end, so no derived flag")
        #expect(!run.state.autoEnded)
        #expect(run.state.lastActivityAt == ms(110))
    }

    @Test("run-epic §1.6 · R8: Carry on from the tile is offered more than 15 minutes after an automatic end")
    func carryOnIsOfferedPastFifteenMinutesAfterAnAutoEnd() async throws {
        let h = try OutboxHarness()
        try h.timed(steps: [])
        let (runId, synced) = try await Self.stoppedAndSynced(h)
        func latest() throws -> ResumableRun? {
            try h.read { db in try ResumableRun.latest(db, topicId: h.topic.id) }
        }
        let manual = try #require(try latest())
        #expect(!manual.autoEnded)
        #expect(manual.gap == nil)
        #expect(manual.offeredUntil == manual.endedAt + RunPresentation.reopenWindowMs, "a stop the owner made")

        let entry = try Self.autoEnded(h, synced)
        let timing = try #require(entry.timing)
        let offer = try #require(try latest())
        #expect(offer.runId == runId)
        #expect(offer.autoEnded)
        #expect(offer.gap == .active, "its reopen is Carry on")
        #expect(offer.isOffered(at: offer.endedAt + RunPresentation.reopenWindowMs + 1), "past the 15 minutes")
        #expect(offer.offeredUntil == timing.startedAt + RunPresentation.entryReopenWindowMs)
        #expect(offer.isOffered(at: offer.offeredUntil))
        #expect(!offer.isOffered(at: offer.offeredUntil + 1), "seven days from the run's start")
        #expect(offer.closes(offsetMs: 250) == RunInstant.date(offer.offeredUntil + 1 - 250))

        // The store's half agrees an hour on, and not once the seven days are over.
        func resumable(after seconds: Double) throws -> Bool {
            let now = h.wall.now().addingTimeInterval(seconds)
            return try h.read { db in try RunOverlay.resumable(db, entryId: runId, now: now) }
        }
        #expect(try resumable(after: 3600))
        #expect(try !resumable(after: 8 * 24 * 3600))
    }
}

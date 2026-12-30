import Foundation
import GRDB
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// Edit times against a queue and a server that is behind (run-epic.md §1.4, §1.9; review F2 and
/// F3 of https://github.com/Richard-Lynch/quickr/pull/474): a timing save never overtakes a
/// change to the run's times still in the outbox, and never drops a lap type a level-3 server
/// would replace.
extension TopicWritesTests {
    static let breath = ["inhale", "hold", "exhale", "rest"].map { TopicTimer.LapType(key: $0, label: $0.capitalized) }

    /// `timing`'s segments as an edit that touches nothing, without the ones at `dropping`.
    static func edit(_ timing: Timing, dropping: Set<Int> = []) -> TimingDraft.Edit {
        let kept = timing.segments.enumerated().filter { !dropping.contains($0.offset) }.map(\.element)
        return TimingDraft.Edit(
            startedAt: timing.startedAt,
            segments: kept.map {
                .init(kind: $0.kind, step: $0.step, endedAt: $0.endedAt, lapType: $0.lapType, excluded: $0.excluded)
            }, skipped: [], pauses: [])
    }

    private func patches() -> [HTTPRequest] { harness.server.requests.filter { $0.method == .patch } }

    @Test("review F2 · an exclude queued from a stopped entry shows on it, and Edit times waits for it")
    func aTimingSaveWaitsForTheQueuedExclude() async throws {
        let h = harness
        try h.timed(steps: [])
        let (runId, entry) = try await RunLocalViewTests.stoppedAndSynced(h)
        let timing = try #require(entry.timing)
        let lap = try #require(timing.segments.last?.eventId)
        // The server is behind: the exclude waits in the queue (run-epic.md §1.9).
        try h.setSyncState("server_api_level = 3")
        h.wall.advance(by: 20)
        #expect(try await h.runs().exclude(runId: runId, target: lap, excluded: true) != nil)
        _ = try await h.outbox().flushNow()
        #expect(try h.runItems.count == 1, "held for the server's update")

        // The entry shows the flag, pending.
        let shown = try #require(try h.view(entry.id))
        #expect(shown.entry.timing?.segments.map(\.excluded) == [false, true])
        #expect(shown.syncState == .pending)
        #expect(shown.entry.revision == entry.revision)
        // The first segment by the run id; clearing the lap's flag again; the last one made wins.
        #expect(try await h.runs().exclude(runId: runId, target: runId, excluded: true) != nil)
        #expect(try await h.runs().exclude(runId: runId, target: lap, excluded: false) != nil)
        #expect(try #require(try h.view(entry.id)).entry.timing?.segments.map(\.excluded) == [true, false])

        // The entry's screen holds Edit times back.
        let model = try await MainActor.run { try EntryMoveModelTests.model(h, entry, load: false) }
        try await model.readQueuedRemove()
        #expect(await MainActor.run { model.excludeQueued && model.holdsEditTimes })
        #expect(
            await MainActor.run { model.editTimesHoldMessage } == ServerLevelGate.waitingText,
            "the wait is for the server's update, and the screen says so")

        // And the write itself refuses: nothing is sent, so the queued flags aren't voided.
        let outcome = await try writes().updateEntryTiming(
            entryId: entry.id, Self.edit(timing), expectedRevision: entry.revision)
        guard case .failed(let message) = outcome else {
            Issue.record("not refused: \(outcome)")
            return
        }
        #expect(message == ServerLevelGate.waitingText)
        #expect(patches().isEmpty)
        #expect(try h.runItems.count == 3)
    }

    @Test("review F2 · an exclude queued under an alias shows on the closed run's entry and holds its timing save")
    func aTimingSaveWaitsForAnExcludeQueuedUnderAnAlias() async throws {
        let h = harness
        let (_, b, lap, exclude) = try await RunWritesTests.closedWithExcludeUnderAlias(h)
        let entryId = try #require(UUID(uuidString: b))
        let shown = try #require(try h.view(entryId))
        let timing = try #require(shown.entry.timing)
        #expect(timing.segments.last?.eventId?.lowercased() == lap)
        #expect(timing.segments.last?.excluded == true, "the flag queued under the alias shows on b's entry")
        #expect(shown.syncState == .pending)
        let changes = try await h.store.queuedRunChanges(runId: b)
        #expect(changes == QueuedRunChanges(types: [.exclude]))

        let model = try await MainActor.run { try EntryMoveModelTests.model(h, shown.entry, load: false) }
        try await model.readQueuedRemove()
        #expect(await MainActor.run { model.editTimesHoldMessage } == "Edit times once the flag has synced.")

        let outcome = await try writes().updateEntryTiming(
            entryId: entryId, Self.edit(timing), expectedRevision: shown.entry.revision)
        guard case .failed(let message) = outcome else {
            Issue.record("not refused: \(outcome)")
            return
        }
        #expect(message == "Edit times once the flag has synced.", "it names the flag, not a removal")
        #expect(patches().isEmpty, "nothing was sent: the queued flag isn't voided")
        #expect(try h.item(exclude.id)?.state.isActive == true)
    }

    @Test("review F3 · a level-3 save is refused when the edited laps no longer follow rotation; never stripped")
    func aLevel3SaveThatNeedsLapTypesIsRefused() async throws {
        let h = harness
        try h.timed(steps: [], laps: Self.breath)
        let (_, entry) = try await RunLocalViewTests.stoppedAndSynced(h, laps: [20, 40, 60], stop: 90)
        let timing = try #require(entry.timing)
        #expect(timing.segments.map(\.lapType) == ["inhale", "hold", "exhale", "rest"])
        try h.setSyncState("server_api_level = 3")
        let writes = try await writes()

        // Remove Hold: Exhale and Rest keep their types, which a level-3 server would rename.
        let removed = Self.edit(timing, dropping: [1])
        #expect(removed.needsLevel4(laps: Self.breath))
        guard
            case .failed(let message) = await writes.updateEntryTiming(
                entryId: entry.id, removed, expectedRevision: entry.revision)
        else {
            Issue.record("not refused")
            return
        }
        #expect(message == ServerLevelGate.waitingText)
        #expect(patches().isEmpty, "nothing was sent")

        // Untouched laps follow rotation: the level-3 shape is sent, and it says the same.
        let plain = Self.edit(timing)
        #expect(!plain.needsLevel4(laps: Self.breath))
        _ = await writes.updateEntryTiming(entryId: entry.id, plain, expectedRevision: entry.revision)
        let sent = try #require(patches().single?.body)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        let segments = try #require((body["timing"] as? [String: Any])?["segments"] as? [[String: Any]])
        #expect(segments.count == 4)
        #expect(segments.allSatisfy { Set($0.keys) == ["kind", "step", "ended_at"] })

        // Once the server reports level 4 the same edit goes, typed.
        try h.setSyncState("server_api_level = 4")
        _ = await writes.updateEntryTiming(entryId: entry.id, removed, expectedRevision: entry.revision)
        let typed = try #require(patches().last?.body)
        let typedBody = try #require(try JSONSerialization.jsonObject(with: typed) as? [String: Any])
        let typedSegments = try #require((typedBody["timing"] as? [String: Any])?["segments"] as? [[String: Any]])
        #expect(typedSegments.map { $0["lap_type"] as? String } == ["inhale", "exhale", "rest"])
    }
}

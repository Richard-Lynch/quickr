import Foundation
import QuickrCore
import QuickrData
import Testing

@testable import QuickR

/// M2-1 (run-epic.md §3.1, https://github.com/Richard-Lynch/quickr/issues/444): a Live Activity
/// button's path through the app's own code, from `perform()` to the local write, the activity's
/// update and the return, timed by `RunLatency`. The centre is a fake and the server answers 503,
/// so this is the app's share only (the spec's 100 ms of the Lock Screen's 400 ms): not the
/// system starting the process, nor ActivityKit drawing. Real time, so only with
/// `QUICKR_UIT_PERF=1`; it reports, and asserts only that every interval was sampled.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["QUICKR_UIT_PERF"] == "1"))
struct RunLatencyIntentTests {
    static let taps = 20

    @Test func aLiveActivityTapIsTimedToItsUpdateAndItsReturn() async throws {
        let (location, topic, runId) = try await LiveActivityTapTests.seeded()
        defer { TestStores.remove(location) }
        let center = AppActivityCenter()
        let environment = LiveActivityTapTests.environment(
            location, transport: RecordingTransport(), activityCenter: center)
        defer { Task { await environment.session?.shutdown() } }
        environment.registerLiveActivityTaps()
        await environment.liveActivities.setEnabled(true)
        // The activity the taps come from: it shows the run's first segment, so each tap's
        // reconciliation has something to update.
        let attributes = RunActivityContent.attributes(serverId: "test-server", topicId: topic.id, topicName: "Coffee")
        let shown = RunActivityState(
            runId: runId, revision: 1, status: "running", startedAt: 0, seg: 0, segStartedAt: 0, label: "A",
            stepIndex: 0, stepCount: 2, nextLabel: "B", pausedAt: nil, pausedMsBeforeSeg: 0, pausedMsInSeg: 0,
            endedAt: nil, activeMs: nil)
        _ = await center.request(attributes, shown, staleDate: Date())

        RunLatency.shared.reset()
        for seg in 0..<Self.taps {
            try await RunActivityTaps.perform(
                RunActivityTap(button: .lap, serverId: "test-server", topicId: topic.id, runId: runId, seg: seg))
            // Past the topic's cooldown (450 ms), so the next tap is a new one.
            try await Task.sleep(for: .milliseconds(500))
        }
        let report = RunLatency.shared.report(notes: false)
        print("PERF intent latency (ms), \(Self.taps) Live Activity taps, the app's own share:\n\(report)")
        let rows = RunLatency.shared.rows().filter { $0.surface == "activity" }
        for interval in [RunLatency.Interval.intentWrite, .intentActivity, .intentReturn] {
            let row = try #require(rows.first { $0.interval == interval }, "\(interval.rawValue) in:\n\(report)")
            #expect(row.count >= Self.taps, "\(interval.rawValue) in:\n\(report)")
        }
    }
}

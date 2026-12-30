import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Synchronization
import Testing

/// `RunLatency` (run-epic.md §3.1, M2-1): the intervals of a tap and of an intent on a fake clock,
/// which tap a mark belongs to, the 200-sample window and the summary's statistics.
@Suite struct RunLatencyTests {
    /// A fake monotonic clock.
    final class Clock: Sendable {
        private let value = Mutex<Duration>(.zero)
        func now() -> Duration { value.withLock { $0 } }
        func advance(_ ms: Int) { value.withLock { $0 += .milliseconds(ms) } }
    }

    private func row(_ latency: RunLatency, _ interval: RunLatency.Interval, _ surface: String) -> RunLatency.Row? {
        latency.rows().first { $0.interval == interval && $0.surface == surface }
    }

    @Test func testIntervalsRecorded() throws {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        latency.touchDown("run.button")
        clock.advance(4)
        latency.mark(.write)
        clock.advance(3)
        latency.mark(.state)
        clock.advance(9)
        latency.mark(.frame)
        clock.advance(20)
        latency.activityUpdated()
        clock.advance(1000)
        latency.mark(.widget)
        clock.advance(200)
        latency.mark(.ack)

        let expected: [(RunLatency.Interval, Double)] = [
            (.tapWrite, 4), (.tapState, 7), (.tapFrame, 16), (.tapActivity, 36), (.tapWidget, 1036), (.tapAck, 1236),
        ]
        for (interval, ms) in expected {
            let found = try #require(row(latency, interval, "run.button"), "\(interval.rawValue)")
            #expect(found.count == 1)
            #expect(found.medianMs == ms, "\(interval.rawValue)")
        }
        #expect(row(latency, .tapFrame, "run.button")?.withinBudget == true)
        #expect(row(latency, .tapWidget, "run.button")?.withinBudget == false)
        #expect(row(latency, .tapWrite, "run.button")?.withinBudget == nil, "no budget for the write alone")
        #expect(row(latency, .intentActivity, "activity") == nil, "no intent was pending")
    }

    @Test func aStageCountsOncePerTapAndAFrameOnlyAfterItsState() {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        latency.mark(.state)  // no tap pending: nothing
        latency.touchDown("home.card")
        clock.advance(5)
        latency.mark(.frame)  // a frame before the state isn't the tap's
        #expect(row(latency, .tapFrame, "home.card") == nil)
        latency.mark(.state)
        clock.advance(5)
        latency.mark(.state)  // the ack's delivery: not a second sample
        latency.mark(.frame)
        clock.advance(5)
        latency.mark(.frame)
        #expect(row(latency, .tapState, "home.card")?.count == 1)
        #expect(row(latency, .tapState, "home.card")?.medianMs == 5)
        #expect(row(latency, .tapFrame, "home.card")?.count == 1)
        #expect(row(latency, .tapFrame, "home.card")?.medianMs == 10)
    }

    @Test func oneMarkClosesEveryPendingTapAndSurfacesAreApart() {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        latency.touchDown("run.pad")
        clock.advance(100)
        latency.touchDown("run.button")
        clock.advance(10)
        latency.mark(.widget)  // one reload shows both writes
        #expect(row(latency, .tapWidget, "run.pad")?.medianMs == 110)
        #expect(row(latency, .tapWidget, "run.button")?.medianMs == 10)
    }

    @Test func aTapTooOldIsDropped() {
        let clock = Clock()
        let latency = RunLatency(now: clock.now, maxAge: .seconds(60))
        latency.touchDown("run.button")
        clock.advance(61_000)
        latency.mark(.ack)
        #expect(latency.rows().isEmpty)
    }

    @Test func anIntentHasItsOwnIntervals() {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        latency.intentBegan("activity")
        clock.advance(12)
        latency.intentMark(.write)
        clock.advance(8)
        latency.activityUpdated()
        clock.advance(800)
        latency.intentMark(.returned)
        #expect(row(latency, .intentWrite, "activity")?.medianMs == 12)
        #expect(row(latency, .intentActivity, "activity")?.medianMs == 20)
        #expect(row(latency, .intentActivity, "activity")?.withinBudget == true)
        #expect(row(latency, .intentReturn, "activity")?.medianMs == 820)
        #expect(row(latency, .tapActivity, "activity") == nil, "no tap was pending")
    }

    @Test func theSummaryIsMedianP95AndWorstOfTheLast200() throws {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        // 1...20 ms, then enough to push the first ones out of the window.
        for ms in 1...20 {
            latency.touchDown("run.button")
            clock.advance(ms)
            latency.mark(.write)
        }
        let twenty = try #require(row(latency, .tapWrite, "run.button"))
        #expect(twenty.count == 20)
        #expect(twenty.medianMs == 10.5)
        #expect(twenty.p95Ms == 19)
        #expect(twenty.worstMs == 20)
        for _ in 0..<RunLatency.capacity {
            latency.touchDown("run.button")
            clock.advance(7)
            latency.mark(.write)
        }
        let window = try #require(row(latency, .tapWrite, "run.button"))
        #expect(window.count == RunLatency.capacity)
        #expect(window.worstMs == 7, "the first twenty left the window")
    }

    @Test func correctionsNotesAndTheReport() {
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        #expect(latency.report(notes: false) == "no samples")
        latency.correction(ms: -250, surface: "offset")
        latency.note("activity update seg=2 rev=7 running took 3.0 ms")
        #expect(row(latency, .correction, "offset")?.worstMs == 250)
        #expect(row(latency, .correction, "offset")?.withinBudget == false)
        let report = latency.report(extra: ["server_offset_ms=14000"])
        #expect(report.contains("correction offset n=1 median=250.0 p95=250.0 worst=250.0 budget=100.0"))
        #expect(report.contains("server_offset_ms=14000"))
        #expect(report.contains("activity update seg=2"))
        #expect(!latency.report(notes: false).contains("activity update"))
        latency.reset()
        #expect(latency.rows().isEmpty)
        #expect(latency.notes().isEmpty)
    }

    /// `RunLatencyWatch` over a real local view: the tap's own delivery isn't an ack; the
    /// delivery after the server's answer is.
    @Test @MainActor func theWatchMarksTheAckWhenAQueuedEventLeaves() async throws {
        let h = try OutboxHarness()
        try h.timed()
        let clock = Clock()
        let latency = RunLatency(now: clock.now)
        var watch = RunLatencyWatch(latency)
        let started = try await h.runs().start(topic: h.ref, version: 1)
        latency.touchDown("run.button")
        watch.observe([try #require(try h.localRun(started.runId))])
        clock.advance(40)
        watch.observe([try #require(try h.localRun(started.runId))])
        #expect(row(latency, .tapAck, "run.button") == nil, "still queued")
        _ = try await h.outbox().flush(force: true, budget: .seconds(10))
        clock.advance(300)
        watch.observe([try #require(try h.localRun(started.runId))])
        #expect(row(latency, .tapAck, "run.button")?.medianMs == 340)
    }
}

import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// lap-move.md §2.3, §5.2 (QuickrData `RunWritesTests`, Phase A): `RunWrites.tap(_:at:)`, the
/// backdated lap, next and pause. It skips the clamp, runs the no-change check against the local
/// view (the server's events plus the queued ones), enqueues with `seg = open.index`, and refuses
/// a value that fails the check with nothing queued.
@Suite(.timeLimit(.minutes(5))) struct RunWritesTests {
    /// A stopwatch run (no steps) started at `Make.t0`, with the wall clock 60 s on.
    private func stopwatch(laps: [TopicTimer.LapType] = []) async throws -> (OutboxHarness, RunWrites, String) {
        let h = try OutboxHarness()
        try h.timed(steps: [], laps: laps)
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        return (h, writes, runId)
    }

    private func refusal(_ body: () async throws -> OutboxEnqueueResult?) async -> RunBackdate.Refused? {
        do {
            _ = try await body()
            return nil
        } catch let refused as RunBackdate.Refused {
            return refused
        } catch {
            Issue.record("unexpected error \(error)")
            return nil
        }
    }

    @Test("A2 · a lap 30 s back is stamped at that instant with seg = open.index, and applies in the local view")
    func backdatedLapApplies() async throws {
        let (h, writes, runId) = try await stopwatch()
        let before = try h.runItems.count
        let t = ms(30)
        let result = try await writes.tap(.lap, runId: runId, at: t)
        guard case .appended(let item) = result else {
            Issue.record("not appended: \(String(describing: result))")
            return
        }
        #expect(try h.runItems.count == before + 1)
        #expect(try h.at(item) == t, "the chosen instant, not the clamp (now is 60 s)")
        #expect(try h.payload(item).event.seg == 0)
        #expect(try h.payload(item).event.type == "lap")
        let run = try #require(try h.localRun(runId))
        #expect(run.state.effects[item.id.lowercased()] == .applied)
        #expect(run.state.segments.map(\.endedAt) == [t])
        #expect(run.state.open?.startedAt == t, "the new lap's clock starts at t")
        #expect(run.state.open?.index == 1)

        // The next ordinary tap is clamped after the latest `at` as usual: now, seg 1.
        let next = try await writes.lap(runId: runId)
        guard case .appended(let plain) = next else {
            Issue.record("not appended")
            return
        }
        #expect(try h.at(plain) == ms(60))
        #expect(try h.payload(plain).event.seg == 1)
    }

    @Test("A2 · `backdate` is the same tap: Next earlier on a step, Pause earlier while running")
    func nextAndPause() async throws {
        let h = try OutboxHarness()
        try h.timed()
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 120)
        let next = try await writes.backdate(.next, runId: runId, at: ms(90))
        #expect(next != nil)
        var run = try #require(try h.localRun(runId))
        #expect(run.state.segments.map(\.label) == ["Shower"])
        #expect(run.state.open?.startedAt == ms(90))
        let pause = try await writes.backdate(.pause, runId: runId, at: ms(100))
        #expect(pause != nil)
        run = try #require(try h.localRun(runId))
        #expect(run.state.pausedSince == ms(100), "paused from t, and paused now")
        #expect(run.status == .paused)
    }

    @Test("A2 · a value at or below the floor is refused (`range`) and nothing is queued")
    func belowTheFloorIsRefused() async throws {
        let (h, writes, runId) = try await stopwatch()
        _ = try await writes.tap(.lap, runId: runId, at: ms(30))
        let before = try h.runItems
        // At the earlier lap itself (the floor), and before it.
        for t in [ms(30), ms(10), ms(-5)] {
            let refused = await refusal { try await writes.tap(.lap, runId: runId, at: t) }
            #expect(refused?.failure == .range, "\(t)")
        }
        let refused = await refusal { try await writes.tap(.lap, runId: runId, at: ms(20)) }
        #expect(refused?.runOpen == true, "the sheet stays open")
        #expect(refused?.range == (ms(30) + 1)...ms(60), "with the range recomputed from the same view")
        // After now: out of range too.
        let future = await refusal { try await writes.tap(.lap, runId: runId, at: ms(61)) }
        #expect(future?.failure == .range)
        #expect(try h.runItems == before, "nothing queued")
    }

    @Test("A2 · the check reads the queued events: a pause before a queued resume is refused")
    func pauseBeforeQueuedResume() async throws {
        let (h, writes, runId) = try await stopwatch()
        h.wall.advance(by: -40)  // 20 s
        _ = try await writes.pause(runId: runId)
        h.wall.advance(by: 20)  // 40 s
        _ = try await writes.resume(runId: runId)
        h.wall.advance(by: 20)  // 60 s
        let before = try h.runItems
        let refused = await refusal { try await writes.tap(.pause, runId: runId, at: ms(30)) }
        #expect(refused?.failure == .range)
        #expect(try h.runItems == before)
        // After the queued resume it applies.
        #expect(try await writes.tap(.pause, runId: runId, at: ms(50)) != nil)
    }

    @Test("A2 · not offered: Pause earlier while paused, Lap earlier on a step, a backdated stop")
    func notOffered() async throws {
        let h = try OutboxHarness()
        try h.timed()
        let writes = h.runs()
        let runId = try await h.start(writes)
        h.wall.advance(by: 60)
        let lap = await refusal { try await writes.tap(.lap, runId: runId, at: ms(30)) }
        #expect(lap?.failure == .notOffered, "a step is open: Lap isn't the primary")
        let stop = await refusal { try await writes.tap(.stop, runId: runId, at: ms(30)) }
        #expect(stop?.failure == .notOffered, "Stop at… is out of scope (Q3)")
        _ = try await writes.pause(runId: runId)
        h.wall.advance(by: 10)
        let pause = await refusal { try await writes.tap(.pause, runId: runId, at: ms(30)) }
        #expect(pause?.failure == .notOffered)
        let unknown = await refusal { try await writes.tap(.lap, runId: UUID().wireString, at: ms(30)) }
        #expect(unknown?.failure == .notOffered, "no such run here")
    }

    @Test("A2 · Pause earlier can't go back past an alert that has fired (alert_floor)")
    func pauseAlertFloor() async throws {
        let laps = [
            TopicTimer.LapType(
                key: "run", label: "Run",
                alerts: [TopicTimer.Alert(key: "half", label: "Half", at: "20s", atMs: 20_000)])
        ]
        let (h, writes, runId) = try await stopwatch(laps: laps)
        let run = try #require(try h.localRun(runId))
        #expect(run.backdateRange(.pause, serverNow: ms(60)) == (ms(20) + 1)...ms(60))
        #expect(run.backdateRange(.lap, serverNow: ms(60)) == (ms(0) + 1)...ms(60), "a lap isn't bound by alerts")
        let refused = await refusal { try await writes.tap(.pause, runId: runId, at: ms(15)) }
        #expect(refused?.failure == .range)
        #expect(try await writes.tap(.pause, runId: runId, at: ms(25)) != nil)
    }

    @Test("A2 · the sheet's range: floor + 1 ms to the plain stamp, nil when nothing can be backdated")
    func range() async throws {
        let (h, writes, runId) = try await stopwatch()
        var run = try #require(try h.localRun(runId))
        #expect(run.backdateNow(serverNow: ms(60)) == ms(60))
        #expect(run.backdateRange(.lap, serverNow: ms(60)) == (ms(0) + 1)...ms(60))
        #expect(run.backdateRange(.next, serverNow: ms(60)) == nil, "no step: Next isn't offered")
        _ = try await writes.lap(runId: runId)  // at 60 s
        run = try #require(try h.localRun(runId))
        #expect(run.backdateNow(serverNow: ms(60)) == ms(60) + 1, "the clamp after the latest at")
        #expect(run.backdateRange(.lap, serverNow: ms(60)) == (ms(60) + 1)...(ms(60) + 1))
        #expect(run.backdateRange(.lap, serverNow: ms(50)) == (ms(60) + 1)...(ms(60) + 1))
    }

    @Test("A2 · the re-check on confirm: a tap queued after the sheet opened refuses the old value")
    func recheckAfterAnotherTap() async throws {
        let (h, writes, runId) = try await stopwatch()
        let opened = try #require(try h.localRun(runId))
        let range = try #require(opened.backdateRange(.lap, serverNow: ms(60)))
        #expect(range.contains(ms(30)), "the sheet offered 30 s")
        // Meanwhile another surface (a widget) laps at 45 s.
        h.wall.advance(by: -15)
        _ = try await h.runs(.widget).lap(runId: runId)
        h.wall.advance(by: 15)
        let before = try h.runItems
        let refused = await refusal { try await writes.backdate(.lap, runId: runId, at: ms(30)) }
        #expect(refused?.failure == .range)
        #expect(refused?.range == (ms(45) + 1)...ms(60))
        #expect(try h.runItems == before, "nothing queued")
    }

    @Test("A2 · the sheet's subtitle names what the tap opens; the preview splits the segment at t")
    func preview() async throws {
        let laps = [TopicTimer.LapType(key: "run", label: "Run"), TopicTimer.LapType(key: "rest", label: "Rest")]
        let (h, _, runId) = try await stopwatch(laps: laps)
        let run = try #require(try h.localRun(runId))
        let lap = try #require(run.backdatePreview(.lap, at: ms(30), now: ms(60)))
        #expect(lap.subtitle == "Start Rest 1")
        #expect(lap.line == "Run 1 would be 0:30 → Rest 1 0:30")
        let pause = try #require(run.backdatePreview(.pause, at: ms(45), now: ms(60)))
        #expect(pause.subtitle == "Pause Run 1")
        #expect(pause.line == "Run 1 would be 0:45 · paused 0:15")
    }

    @Test("A2 · the seven-day cap: a one-instant range before the anchor is enabled, an empty one isn't")
    func sevenDayCapBoundary() async throws {
        let week = 7.0 * 24 * 60 * 60
        let (h, writes, runId) = try await stopwatch()
        h.wall.advance(by: week)  // now: a week and 60 s after the start
        _ = try #require(try await writes.backdate(.lap, runId: runId, at: ms(week - 0.001)))
        var run = try #require(try h.localRun(runId))
        let now = ms(week + 60)
        #expect(run.backdateRange(.lap, serverNow: now) == ms(week)...ms(week), "one instant: the cap")
        #expect(run.canBackdate(.lap, serverNow: now), "an instant before the anchor")
        _ = try #require(try await writes.backdate(.lap, runId: runId, at: ms(week)))
        run = try #require(try h.localRun(runId))
        #expect(run.backdateRange(.lap, serverNow: now) == nil)
        #expect(!run.canBackdate(.lap, serverNow: now))
    }

    @Test("A2 · a range of the anchor alone (a future-dated event in the floor) isn't enabled")
    func anchorOnlyRangeDisabled() async throws {
        let (h, _, runId) = try await stopwatch()
        let run = try #require(try h.localRun(runId))
        // With no laps the range is [start + 1 ms, now]: enabled.
        #expect(run.canBackdate(.lap, serverNow: ms(60)))
        // At the start's own instant there is nothing earlier to pick.
        #expect(!run.canBackdate(.lap, serverNow: ms(0)))
    }
}

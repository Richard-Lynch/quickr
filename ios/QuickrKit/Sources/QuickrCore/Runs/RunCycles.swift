import Foundation

// Cycles (docs/specs/run-epic.md §1.6): derived from a run's lap segments, never stored. Pinned
// by `shared/fixtures/run-cycle-vectors.json`.

/// One cycle of a run: a round of the timer's lap types ("Inhale → Hold → Exhale → Rest").
public struct RunCycle: Sendable, Hashable, Identifiable {
    /// 1-based, in time order.
    public var index: Int
    /// The cycle's laps, as indexes into the `segments` array `RunCycles.cycles` was given (the
    /// steps among them included in the count, so they index that array directly). Never empty.
    public var segments: Range<Int>

    public var id: Int { index }

    public init(index: Int, segments: Range<Int>) {
        self.index = index
        self.segments = segments
    }
}

public enum RunCycles {
    /// Over the lap segments in time order, a new cycle starts at every lap whose type is the
    /// timer's **first** lap type, and at the first lap of the run. Steps belong to no cycle
    /// (they come before the laps). With fewer than two lap types, or no timer, there are none.
    public static func cycles(_ segments: [RunSegment], timer: TopicTimer?) -> [RunCycle] {
        guard let timer, timer.laps.count >= 2, let first = timer.laps.first?.key else { return [] }
        var out: [RunCycle] = []
        for (i, segment) in segments.enumerated() where segment.kind == .lap {
            if out.isEmpty || segment.lapType == first {
                out.append(RunCycle(index: out.count + 1, segments: i..<(i + 1)))
            } else {
                out[out.count - 1].segments = out[out.count - 1].segments.lowerBound..<(i + 1)
            }
        }
        return out
    }

    /// The 1-based number of the cycle the open lap is in; nil when the timer has no cycles, the
    /// run isn't open, or its open segment is a step.
    public static func current(_ state: RunState, timer: TopicTimer?) -> Int? {
        guard let timer, timer.laps.count >= 2, let open = state.open, open.kind == .lap else { return nil }
        let closed = cycles(state.segments, timer: timer).count
        return closed == 0 || open.lapType == timer.laps.first?.key ? closed + 1 : closed
    }
}

extension RunFold {
    /// The instant a running run becomes due for its automatic end (run-epic.md §1.6):
    /// `lastActivityAt` plus the timer's `autoEndMs`. Nil when the timer has none, and when the run
    /// is paused or closed (a paused run is never due). Only the server ends a run; a client shows
    /// this instant, and never sends the stop.
    public static func autoEndAt(_ state: RunState, timer: TopicTimer?) -> Int? {
        guard let ms = timer?.autoEndMs, state.status == .running, let last = state.lastActivityAt else { return nil }
        return last + ms
    }
}

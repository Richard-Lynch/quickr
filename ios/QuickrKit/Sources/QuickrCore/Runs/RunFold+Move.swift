import Foundation

// Fold v5's pass 3 (lap-move.md §3.3, normative): moves retime segment boundaries and pause edges,
// by arrival, each judged against the instants the moves before it left; then every segment and
// pause is rebuilt from the final instants. A port of `_Retime` and `_Clock.retime` in
// backend/app/services/run_fold.py. `moveTargets` exposes the same windows to the clients (the
// adjust-time sheet's range, §3.5).

/// A boundary or pause edge a `move` can retime now (lap-move.md §3.3), with its window.
public struct RunMoveTarget: Sendable, Hashable {
    public enum Edge: Sendable, Hashable {
        /// The boundary that opens segment `index` (≥ 1): a closed one of `state.segments`, or the
        /// open segment when `index == state.open?.index`. Segment 0's start (the run's) isn't
        /// movable.
        case segmentStart(Int)
        /// Pause `index`'s start: one of `state.pauses`, or the open pause (`pausedSince`) when
        /// `index == state.pauses.count`.
        case pauseStart(Int)
        /// Closed pause `index`'s end.
        case pauseEnd(Int)
        /// Fold v6 (run-epic.md §1.5, §1.3): the run's start (the target is the run id), its
        /// current terminal stop, and an applied mark (by its event id).
        case runStart
        case runEnd
        case mark(String)
    }

    /// The event a move names (`RunEventIn.target`): the boundary's next or lap, the edge's user
    /// pause or resume. Lowercase.
    public var target: String
    public var edge: Edge
    /// The boundary's current instant (after the moves already folded), epoch ms.
    public var at: Int
    /// The window, exclusive at both ends (`lo < to < hi`): the neighbours, the gaps' walls, the
    /// run's start and its end, and 7 days after the start event (so an open run's latest boundary
    /// or edge is bounded there, and by the move's own `at`, "now"). `hi` is nil only when
    /// unbounded: an open run's start with nothing after it, an open run's mark.
    public var lo: Int
    public var hi: Int?

    public init(target: String, edge: Edge, at: Int, lo: Int, hi: Int?) {
        self.target = target
        self.edge = edge
        self.at = at
        self.lo = lo
        self.hi = hi
    }

    /// The instants a move made now may take (`to`): `lo + 1 ... min(hi − 1, now)`, as the fold
    /// judges it (`lo < to < hi` and `to ≤ at`, the move's stamp being `now`). Nil when empty.
    /// `now` is the stamp the move gets (server clock, `LocalRun.backdateNow`). The run's start,
    /// its stop and a mark must be strictly before the move's stamp (`to < at`, run-epic.md §1.5),
    /// so their range ends at `now − 1`.
    public func range(now: Int) -> ClosedRange<Int>? {
        let upper = min(hi.map { $0 - 1 } ?? Int.max, beforeStamp ? now - 1 : now)
        return lo + 1 <= upper ? (lo + 1)...upper : nil
    }

    /// Whether the fold would apply a move of this target to `to`, stamped `at`.
    public func accepts(_ to: Int, stampedAt at: Int) -> Bool {
        lo < to && to < (hi ?? Int.max) && (beforeStamp ? to < at : to <= at)
    }

    /// The fold v6 targets, which a move can't retime to its own stamp (`move_start`, `move_stop`
    /// and `move_mark` of `run_fold.py`: `to < moved_at`; a boundary or pause edge: `to ≤ at`).
    private var beforeStamp: Bool {
        switch edge {
        case .runStart, .runEnd, .mark: true
        case .segmentStart, .pauseStart, .pauseEnd: false
        }
    }
}

extension RunFold {
    /// Every boundary and pause edge of the run that a move can retime now, with its window
    /// (lap-move.md §3.3): the local view's fold v5 of `events` (in arrival order, the queued ones
    /// last, so queued moves are already applied). Only for an open or stopped run (none for a
    /// discarded one). A gap's edges are never targets (`no_target`). Fold v6 (run-epic.md §1.5,
    /// §1.3) adds the run's start (`.runStart`), its terminal stop (`.runEnd`, a stopped run only)
    /// and each applied mark (`.mark`); their windows already hold the 24-hour and 7-day bounds.
    public static func moveTargets(
        runId: String, timer: TopicTimer, events: [RunEvent], frozen: RunFrozen? = nil
    ) throws -> [RunMoveTarget] {
        let (state, retime) = try folded(runId: runId, timer: timer, events: events, frozen: frozen)
        guard state.status != .discarded else { return [] }
        return retime.targets(marks: state.marks)
    }

    /// The event that opened the run's open segment: its `next` or `lap` (lowercase), or the run's
    /// own id for segment 0, which the start opened. Nil once the run isn't open. A move retimes
    /// the segment but never changes its opener, so this keys what must not happen twice in it
    /// (lap-move.md §3.6: the fired-alert record).
    public static func openerId(runId: String, timer: TopicTimer, events: [RunEvent]) throws -> String? {
        let (state, retime) = try folded(runId: runId, timer: timer, events: events, frozen: nil)
        guard state.status.isOpen, state.open != nil else { return nil }
        return retime.opener ?? runId.lowercased()
    }

    /// Pass 3's instants (lap-move.md §3.3). `b[i]` is boundary `b_{i+1}`, the opener of segment
    /// `i + 1` (the closed segments', then the open one's); `edges[j]` is folded pause `P_j`'s
    /// `(start, end)` in time order, gap pauses included, the open one last with `end` nil.
    /// `walls` are the in-range gaps `(S.at, R.at)` whose gap pause isn't removed; `bEnd` is the
    /// terminal stop's instant (nil: unbounded). Fold v6 (run-epic.md §1.5): `b0` and `bEnd` move
    /// too, and so does each mark's instant (`markAt`).
    struct Retime {
        enum Mark: Hashable {
            case boundary(Int)
            case start(Int)
            case end(Int)
        }

        let runId: String
        let originalStart: Int
        var b0: Int
        var bEnd: Int?
        /// The terminal stop (lowercase id); nil while the run isn't stopped.
        let terminalId: String?
        /// The pause the terminal stop ended (a run stopped while paused): its end IS the stop.
        let stopPause: Int?
        /// Each mark's instant, after any move.
        var markAt: [String: Int] = [:]
        let walls: [(stop: Int, reopen: Int)]
        var b: [Int]
        var edges: [(start: Int, end: Int?)]
        /// Target id (lowercase) → what a move of it retimes. By provenance only, never by owner
        /// (`RunPause.id`).
        var movable: [String: Mark] = [:]
        /// The open segment's opener (nil: the start).
        let opener: String?

        init(
            _ clock: RunFold.Clock, runId: String, startedAt: Int, walls: [(stop: Int, reopen: Int)], stop: RunEvent?,
            stopEndedPause: Bool, marks: [RunEvent]
        ) {
            self.runId = runId
            originalStart = startedAt
            b0 = startedAt
            bEnd = stop?.at
            terminalId = stop?.id.lowercased()
            stopPause = stopEndedPause ? clock.pauses.count - 1 : nil
            for e in marks { markAt[e.id.lowercased()] = e.at }
            opener = clock.openEvent.id
            self.walls = walls
            // With no closed segment, the open one is segment 0 (the start's): nothing to move.
            let hasOpen = !clock.closed.isEmpty
            b = clock.closed.dropFirst().map(\.startedAt) + (hasOpen ? [clock.openStart] : [])
            let ids = clock.closed.dropFirst().map(\.eventId) + (hasOpen ? [clock.openEvent.id] : [])
            edges = clock.pauses.map { (start: $0.start, end: Optional($0.end)) }
            if let since = clock.pausedSince { edges.append((since, nil)) }
            for (i, id) in ids.enumerated() {
                if let id { movable[id] = .boundary(i) }
            }
            for (j, p) in clock.pauses.enumerated() {
                if let id = p.startId { movable[id] = .start(j) }
                if let id = p.endId { movable[id] = .end(j) }
            }
            if clock.pausedSince != nil, let id = clock.startId { movable[id] = .start(clock.pauses.count) }
        }

        /// Every gap is a wall: its S.at when `x` is in it (S.at ≤ x ≤ R.at), its R.at when it lies
        /// before `x`; the nearest one below.
        func wallLo(_ x: Int) -> Int {
            walls.map { $0.stop <= x && x <= $0.reopen ? $0.stop : $0.reopen < x ? $0.reopen : Int.min }.max()
                ?? Int.min
        }

        /// The nearest wall above `x`: R.at when `x` is in the gap, S.at when the gap lies after it.
        func wallHi(_ x: Int) -> Int {
            walls.map { $0.stop <= x && x <= $0.reopen ? $0.reopen : $0.stop > x ? $0.stop : Int.max }.min()
                ?? Int.max
        }

        /// The open interval `(lo, hi)` a move of this boundary or edge must land in (`Int.max`:
        /// unbounded above).
        func window(_ mark: Mark) -> (lo: Int, hi: Int) {
            let (lo, hi) = unbounded(mark)
            return (lo, min(hi, originalStart + RunFold.maxRunMs + 1))
        }

        private func unbounded(_ mark: Mark) -> (lo: Int, hi: Int) {
            let end = bEnd ?? Int.max
            switch mark {
            case .boundary(let k):
                let x = b[k]
                let lo = max(k > 0 ? b[k - 1] : b0, wallLo(x))
                return (lo, min(k + 1 < b.count ? b[k + 1] : end, wallHi(x)))
            case .start(let k):
                let (start, stop) = edges[k]
                let previousEnd = k > 0 ? edges[k - 1].end ?? Int.min : Int.min
                let lo = max(b0, previousEnd, wallLo(start))
                return (lo, min(stop ?? Int.max, end, wallHi(start)))
            case .end(let k):
                let (start, stop) = edges[k]
                let x = stop ?? Int.max  // an open pause has no end to move (never a mark)
                let nextStart = k + 1 < edges.count ? edges[k + 1].start : Int.max
                return (max(start, wallLo(x)), min(nextStart, end, wallHi(x)))
            }
        }

        /// Judge one move against the current instants; retime its target when it applies.
        mutating func move(_ m: RunEvent, seen: [String: RunEvent], removed: [String: RunEvent]) -> RunEffect {
            let target = (m.target ?? "").lowercased()
            if removed[target] != nil { return .void(.deleted) }
            if let t = seen[target], t.type == .resume, removed[(t.pauseId ?? "").lowercased()] != nil {
                return .void(.deleted)
            }
            if let t = seen[target], let to = m.to, [.start, .stop, .mark].contains(t.type) {
                // run-epic.md §1.5, §1.3
                let reason: VoidReason?
                switch t.type {
                case .start: reason = moveStart(to: to, movedAt: m.at)
                case .stop: reason = moveStop(target, to: to, movedAt: m.at)
                default: reason = moveMark(target, to: to, movedAt: m.at)
                }
                return RunEffect(reason)
            }
            // A stale or void tap, a resume that ended nothing, a gap's edge.
            guard let mark = movable[target], let to = m.to else { return .void(.noTarget) }
            let (lo, hi) = window(mark)
            // Nothing happens later than 7 days after the start event, moved or tapped (§5
            // `too_long`, run-epic.md §1.6): `window` holds that bound too.
            guard lo < to, to < hi, to <= m.at else { return .void(.outOfRange) }
            switch mark {
            case .boundary(let k): b[k] = to
            case .start(let k): edges[k].start = to
            case .end(let k): edges[k].end = to
            }
            return .applied
        }

        /// The start's window (run-epic.md §1.5), exclusive: after the original start less 24 hours
        /// and before the first boundary, the first pause, the first gap and the end; the run stays
        /// within 7 days of its end.
        func startWindow() -> (lo: Int, hi: Int) {
            let hi = min(
                b.first ?? Int.max, edges.first?.start ?? Int.max, walls.map(\.stop).min() ?? Int.max,
                bEnd ?? Int.max)
            var lo = originalStart - RunFold.startMoveBackMs
            if let bEnd { lo = max(lo, bEnd - RunFold.maxRunMs - 1) }
            return (lo, hi)
        }

        /// The terminal stop's window (run-epic.md §1.5), exclusive: after the last boundary, the
        /// last pause and the last gap; the run stays within 7 days. The pause that stop ended ends
        /// with it, so its start is the bound.
        func stopWindow() -> (lo: Int, hi: Int) {
            var lo = b.last ?? b0
            if let last = edges.last {
                lo = max(lo, edges.count - 1 == stopPause ? last.start : last.end ?? last.start)
            }
            lo = max(lo, walls.map(\.reopen).max() ?? Int.min)
            return (lo, b0 + RunFold.maxRunMs + 1)
        }

        mutating func moveStart(to: Int, movedAt: Int) -> VoidReason? {
            let (lo, hi) = startWindow()
            guard lo < to, to < min(hi, movedAt) else { return .outOfRange }
            b0 = to
            return nil
        }

        /// Only the current terminal stop: a reopened stop is a gap edge.
        mutating func moveStop(_ target: String, to: Int, movedAt: Int) -> VoidReason? {
            guard target == terminalId else { return .noTarget }
            let (lo, hi) = stopWindow()
            guard lo < to, to < min(hi, movedAt) else { return .outOfRange }
            bEnd = to
            if let stopPause { edges[stopPause].end = to }
            return nil
        }

        /// A mark, to inside the run and before the move's own stamp. Gaps are no walls for a mark.
        mutating func moveMark(_ target: String, to: Int, movedAt: Int) -> VoidReason? {
            guard b0 < to, to < min(bEnd ?? Int.max, movedAt) else { return .outOfRange }
            markAt[target] = to
            return nil
        }

        /// The movable boundaries and edges at their current instants, in time order (then by id);
        /// with them the run's start, its terminal stop and the applied `marks` (run-epic.md §1.5).
        func targets(marks: [RunMark] = []) -> [RunMoveTarget] {
            var extra: [RunMoveTarget] = []
            let start = startWindow()
            extra.append(
                RunMoveTarget(
                    target: runId, edge: .runStart, at: b0, lo: start.lo, hi: start.hi == Int.max ? nil : start.hi))
            if let terminalId, let bEnd {
                let stop = stopWindow()
                extra.append(RunMoveTarget(target: terminalId, edge: .runEnd, at: bEnd, lo: stop.lo, hi: stop.hi))
            }
            for mark in marks {
                extra.append(RunMoveTarget(target: mark.id, edge: .mark(mark.id), at: mark.at, lo: b0, hi: bEnd))
            }
            return (extra + boundaryTargets()).sorted {
                $0.at != $1.at ? $0.at < $1.at : codePointLess($0.target, $1.target)
            }
        }

        private func boundaryTargets() -> [RunMoveTarget] {
            movable.map { id, mark -> RunMoveTarget in
                let (lo, hi) = window(mark)
                let edge: RunMoveTarget.Edge
                let at: Int
                switch mark {
                case .boundary(let k):
                    edge = .segmentStart(k + 1)
                    at = b[k]
                case .start(let k):
                    edge = .pauseStart(k)
                    at = edges[k].start
                case .end(let k):
                    edge = .pauseEnd(k)
                    at = edges[k].end ?? Int.max
                }
                return RunMoveTarget(target: id, edge: edge, at: at, lo: lo, hi: hi)
            }
        }
    }
}

extension RunFold.Clock {
    /// Pass 3 (lap-move.md §3.3, run-epic.md §1.5): judge each move in arrival order against the
    /// current instants and retime the boundary, pause edge, start, stop or mark it names, then
    /// rebuild the segments and pauses from the final instants. Runs after pass 2 (and the stop's
    /// end of an open pause) and before the terminal closes the open segment. Returns the final
    /// instants: `b0` and `bEnd` are the run's start and (when stopped) its end after any move.
    mutating func retime(
        runId: String, startedAt: Int, arrival: RunFold.Arrival, walls: [(stop: Int, reopen: Int)], stop: RunEvent?,
        stopEndedPause: Bool, effects: inout [String: RunEffect]
    ) -> RunFold.Retime {
        var r = RunFold.Retime(
            self, runId: runId, startedAt: startedAt, walls: walls, stop: stop, stopEndedPause: stopEndedPause,
            marks: arrival.marks)
        guard !arrival.moves.isEmpty else { return r }
        for m in arrival.moves {
            effects[m.id.lowercased()] = r.move(m, seen: arrival.seen, removed: removed)
        }
        // Rebuild every segment and pause from the final instants.
        let b = r.b
        closed = closed.enumerated().map { k, c in
            Closed(
                step: c.step, startedAt: k == 0 ? r.b0 : b[k - 1], endedAt: b[k], eventId: c.eventId,
                openedBy: c.openedBy, named: c.named)
        }
        openStart = b.last ?? r.b0
        pauses = zip(pauses, r.edges).compactMap { p, e in
            e.end.map { RunPause(start: e.start, end: $0, id: p.id, startId: p.startId, endId: p.endId) }
        }
        if pausedSince != nil, let open = r.edges.last { pausedSince = open.start }
        return r
    }
}

import Foundation

// What Move offers on the two surfaces (lap-move.md §4.2, §4.3): the live run table's boundary
// sheet, and the entry detail's per-row Move…. Pure, so the host tests pin it
// (`RunMoveUITests`); the windows themselves are pass 3's (`RunMoveTarget`).

/// A clock time with seconds, 24-hour: "14:02:31" (the adjust-time readout's and the boundary
/// sheet's).
public enum RunClockText {
    public static func clock(_ ms: Int, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        return "\(two(c.hour)):\(two(c.minute)):\(two(c.second))"
    }
}

/// A live table row's boundary (lap-move.md §4.2, D5): the start of the row's segment, with what
/// the boundary sheet (`run.boundary`) offers. A row is tappable only when the sheet has an action
/// (the run's start, segment 0's, has none).
public struct RunBoundary: Sendable, Hashable, Identifiable {
    /// The row's id (`RunPresentation.Row.id`: a step key or "lap.{n}").
    public var id: String
    /// The segment's label ("Rest 2").
    public var label: String
    /// Its index in the run (the closed segments', then the open one's): the `segmentStart` edge.
    public var index: Int
    /// The boundary's instant now.
    public var startedAt: Int
    /// The open segment: its Move is "Started late?".
    public var isOpen: Bool
    /// Move…: the boundary's window, when it can be moved (never a gap's edge or the run's start).
    public var move: RunMoveTarget?
    /// Remove…: the lap's opening `lap` event (a step boundary, opened by `next` or `skip`, can't be
    /// removed, timers2.md §3.4).
    public var removeTarget: String?

    public init(
        id: String, label: String, index: Int, startedAt: Int, isOpen: Bool, move: RunMoveTarget?,
        removeTarget: String?
    ) {
        self.id = id
        self.label = label
        self.index = index
        self.startedAt = startedAt
        self.isOpen = isOpen
        self.move = move
        self.removeTarget = removeTarget
    }

    /// The row opens the sheet.
    public var hasActions: Bool { move != nil || removeTarget != nil }

    /// The sheet's title: "Rest 2 started at 14:02:31".
    public func title(timeZone: TimeZone = .current) -> String {
        "\(label) started at \(RunClockText.clock(startedAt, timeZone: timeZone))"
    }

    /// Move's button: "Move the start of Rest 2…"; the open segment's "Started late? Move the
    /// start of Rest 2".
    public var moveTitle: String {
        isOpen ? "Started late? Move the start of \(label)" : "Move the start of \(label)…"
    }

    /// The adjust-time sheet's title over this boundary.
    public var sheetTitle: String { "Move the start of \(label)" }

    /// The remove confirm's words (the entry detail's, content-display.md §3.2).
    public static let removeTitle = "Remove this lap?"
    public static let removeMessage = "Its time joins the previous segment."

    /// Every row of the live table with an action, by row id (`RunPresentation.rows`' ids). `events`
    /// are the local view's (to tell a lap from a step boundary for the open segment), `targets`
    /// the view's `moveTargets()`.
    public static func boundaries(
        _ state: RunState, steps: [TopicTimer.Step]?, events: [RunEvent], targets: [RunMoveTarget]
    ) -> [String: RunBoundary] {
        var out: [String: RunBoundary] = [:]
        func add(_ id: String, _ b: RunBoundary) { if b.hasActions { out[id] = b } }
        var lap = 0
        for (k, segment) in state.segments.enumerated() {
            let id: String
            if segment.kind == .lap {
                lap += 1
                id = "lap.\(lap)"
            } else {
                guard let key = segment.step, steps?.contains(where: { $0.key == key }) == true else { continue }
                id = key
            }
            guard k > 0 else { continue }  // the run's start: nothing to move or remove
            let move = targets.first { $0.edge == .segmentStart(k) }
            let remove = segment.kind == .lap && segment.openedBy == .lap ? segment.eventId?.lowercased() : nil
            add(
                id,
                RunBoundary(
                    id: id, label: segment.label, index: k, startedAt: move?.at ?? segment.startedAt, isOpen: false,
                    move: move, removeTarget: remove))
        }
        if let open = state.open, open.index > 0 {
            let id: String?
            switch open.kind {
            case .lap: id = "lap.\(lap + 1)"
            case .step: id = open.step.flatMap { key in steps?.contains { $0.key == key } == true ? key : nil }
            }
            if let id {
                let move = targets.first { $0.edge == .segmentStart(open.index) }
                let opener = move.flatMap { m in events.first { $0.id.lowercased() == m.target } }
                let remove = open.kind == .lap && opener?.type == .lap ? opener?.id.lowercased() : nil
                add(
                    id,
                    RunBoundary(
                        id: id, label: open.label, index: open.index, startedAt: move?.at ?? open.startedAt,
                        isOpen: true, move: move, removeTarget: remove))
            }
        }
        return out
    }
}

/// The adjust-time sheet's preview line for a move (lap-move.md §4.1): the segments either side
/// of the boundary at the picked instant, or the pause's new length.
public enum RunMovePreview {
    /// The paused time in `[a, b)` (or `[b, a)`), signed like `b − a`.
    static func paused(_ a: Int, _ b: Int, pauses: [(start: Int, end: Int)]) -> Int {
        let (lo, hi) = (min(a, b), max(a, b))
        let total = pauses.reduce(0) { sum, p in sum + max(0, min(hi, p.end) - max(lo, p.start)) }
        return b >= a ? total : -total
    }

    /// Moving segment `index`'s start from `at` to `to`: "Lap 1 1:15 · Lap 2 0:35" (the previous
    /// segment, then this one when it's closed). `segments` are the closed ones (the open one is
    /// past them); `pausedSince` an open pause (until `now`).
    public static func boundary(
        index: Int, at: Int, to: Int, segments: [RunSegment], open: RunOpenSegment?, pauses: [RunPause],
        pausedSince: Int? = nil, now: Int
    ) -> String {
        var spans = pauses.map { (start: $0.start, end: $0.end) }
        if let pausedSince { spans.append((pausedSince, now)) }
        let shift = (to - at) - paused(at, to, pauses: spans)
        var parts: [String] = []
        if index > 0, index - 1 < segments.count {
            let previous = segments[index - 1]
            parts.append("\(previous.label) \(DurationFormat.format(previous.activeMs + shift))")
        }
        if index < segments.count {
            let this = segments[index]
            parts.append("\(this.label) \(DurationFormat.format(this.activeMs - shift))")
        } else if let open, open.index == index {
            parts.append("\(open.label) from \(RunClockText.clock(to))")
        }
        return parts.joined(separator: " · ")
    }

    /// Moving a pause's start or end: "Pause 0:30".
    public static func pause(_ pause: RunPause, edge: RunMoveTarget.Edge, to: Int) -> String {
        let ms: Int
        switch edge {
        case .pauseStart: ms = pause.end - to
        case .pauseEnd: ms = to - pause.start
        case .segmentStart, .runStart, .runEnd, .mark: ms = pause.end - pause.start
        }
        return "Pause \(DurationFormat.format(ms))"
    }
}

extension EntryTimingModel {
    /// A row's Move… on the entry detail (lap-move.md §4.3): the boundary or pause edges it can
    /// retime, whether it can be sent now, and its accessibility identifier. A pause row with both
    /// edges movable first asks "Move start" / "Move end".
    public struct Move: Sendable, Hashable {
        public struct Choice: Sendable, Hashable, Identifiable {
            /// "Move start", "Move end", or the segment's "Move the start of Rest 2".
            public var title: String
            public var target: RunMoveTarget
            public var id: String { target.target }
        }

        /// The windows to pick from (empty while the run's events aren't here).
        public var choices: [Choice]
        public var enabled: Bool
        /// `entry.timing.move.<i>` on a segment row, `entry.timing.pause.move.<j>` on a pause.
        public var identifier: String
        /// "Move Rest 1", "Move pause, 20 seconds".
        public var label: String
        /// Why a disabled Move is disabled ("Connect to move times."); nil when enabled.
        public var hint: String?
        /// The sheet's title: "Move the start of Rest 1", "Move the pause".
        public var sheetTitle: String
    }

    /// The disabled Move's words without the run's events (lap-move.md §3.5).
    public static let connectToMove = "Connect to move times."
    /// The disabled Move's words while the entry has a change waiting to sync (§4.3: "pending").
    public static let moveAfterSync = "Move once the last change has synced."

    /// Move… on `row`, or nil: by Remove's rules, never on an edited timing or a row without ids
    /// (pre-v2/v5), and never on the first segment (the run's start). `targets` are the windows
    /// from the run's events (`EntryMoveAvailability.available`); nil while the events aren't here,
    /// which shows the Move disabled ("Connect to move times."). With the events, a boundary or
    /// edge that isn't a target (a gap's edge) has no Move. `busy`: a Move is being sent, or the
    /// entry has a change waiting to sync (pending): shown disabled, "Move once the last change has
    /// synced."
    public static func move(_ row: Row, in timing: Timing, targets: [RunMoveTarget]?, busy: Bool = false) -> Move? {
        guard !timing.edited else { return nil }
        switch row {
        case .segment(let index, let segment):
            guard index > 0, let id = segment.eventId?.lowercased() else { return nil }
            let title = "Move the start of \(segment.label)"
            var choices: [Move.Choice] = []
            if let targets {
                guard let target = targets.first(where: { $0.target == id }) else { return nil }
                choices = [Move.Choice(title: title, target: target)]
            }
            return Move(
                choices: choices, enabled: targets != nil && !busy, identifier: "entry.timing.move.\(index)",
                label: "Move \(segment.label)", hint: hint(targets: targets, busy: busy), sheetTitle: title)
        case .pause(let index, let pause):
            let ids = [pause.startId, pause.endId].map { $0?.lowercased() }
            guard ids.contains(where: { $0 != nil }) else { return nil }
            var choices: [Move.Choice] = []
            if let targets {
                if let id = ids[0], let t = targets.first(where: { $0.target == id && $0.edge.isPauseStart }) {
                    choices.append(Move.Choice(title: "Move start", target: t))
                }
                if let id = ids[1], let t = targets.first(where: { $0.target == id && !$0.edge.isPauseStart }) {
                    choices.append(Move.Choice(title: "Move end", target: t))
                }
                if choices.isEmpty { return nil }
            }
            return Move(
                choices: choices, enabled: targets != nil && !busy, identifier: "entry.timing.pause.move.\(index)",
                label: "Move pause, \(RunPresentation.spoken(pause.end - pause.start))",
                hint: hint(targets: targets, busy: busy), sheetTitle: "Move the pause")
        }
    }
}

extension EntryTimingModel {
    fileprivate static func hint(targets: [RunMoveTarget]?, busy: Bool) -> String? {
        targets == nil ? connectToMove : busy ? moveAfterSync : nil
    }
}

extension RunMoveTarget.Edge {
    var isPauseStart: Bool {
        if case .pauseStart = self { return true }
        return false
    }

    /// A segment's start or a pause's start (not a pause's end).
    public var isStart: Bool {
        if case .pauseEnd = self { return false }
        return true
    }
}

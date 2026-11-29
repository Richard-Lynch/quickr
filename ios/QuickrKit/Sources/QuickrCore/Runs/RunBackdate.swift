import Foundation

/// Backdated taps: the floor and the no-change check (docs/specs/lap-move.md §2.2).
///
/// A backdated tap is an ordinary `lap`, `next` or `pause` whose `at` the user chose, earlier
/// than now ("Lap earlier…"). The fold already orders taps by `at`, so nothing on the wire
/// changes; what this decides is *which* earlier instants are safe. The port of
/// backend/app/services/run_backdate.py (the reference); the PWA's `lib/runs/backdate.ts` is the
/// other port, and `shared/fixtures/run-backdate-vectors.json` is the contract all three check.
///
/// - `check` is the normative guard: folding the local view with the candidate leaves every
///   known event with its effect and every segment and pause with its owner.
/// - `floor` and `range` are the conservative bound the sheet shows before a time is picked.
///   Every instant in the range passes the check.
public enum RunBackdate {
    /// The taps that can be backdated (§2.1).
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case lap, next, pause

        public var eventType: RunEventType {
            switch self {
            case .lap: .lap
            case .next: .next
            case .pause: .pause
            }
        }
    }

    /// The §2.2 condition a candidate failed, in the reference's names.
    public enum Failure: String, Sendable, Hashable, CaseIterable, Error {
        case notOffered = "not_offered"
        case range
        case notApplied = "not_applied"
        case effectChanged = "effect_changed"
        case segmentOwner = "segment_owner"
        case pauseOwner = "pause_owner"
    }

    /// `check`'s outcome: `failure` is nil when the tap is allowed; `eventId` (lowercase) names
    /// the event whose effect changed (`effectChanged` only).
    public struct Check: Sendable, Hashable {
        public var failure: Failure?
        public var eventId: String?

        public init(_ failure: Failure? = nil, eventId: String? = nil) {
            self.failure = failure
            self.eventId = eventId
        }

        public var ok: Bool { failure == nil }
        public static let ok = Check()
    }

    /// A backdated tap the writer refused (lap-move.md §2.3): nothing was enqueued. It carries
    /// what the sheet needs to stay open (§2.2's re-check on confirm): whether the run is still
    /// open, and the range recomputed from the same local view the check read.
    public struct Refused: Error, Sendable, Hashable {
        public var failure: Failure
        public var eventId: String?
        /// The run is still open in the local view (else the sheet closes).
        public var runOpen: Bool
        /// The range now (nil: nothing can be backdated now).
        public var range: ClosedRange<Int>?

        public init(_ failure: Failure, eventId: String? = nil, runOpen: Bool = false, range: ClosedRange<Int>? = nil) {
            self.failure = failure
            self.eventId = eventId
            self.runOpen = runOpen
            self.range = range
        }
    }

    /// Void reasons that depend on the open segment (lap floor) or the open pause (pause floor) at
    /// the event's instant: a new boundary before such an event can change its reason.
    private static let segmentVoid: Set<VoidReason> = [.stale, .noStep]
    private static let pauseVoid: Set<VoidReason> = [.alreadyPaused, .notPaused, .stale]

    /// §2.1: Lap at… while Lap is the primary action, Next at… while Next is, Pause at… while
    /// running.
    public static func offered(_ kind: Kind, _ state: RunState) -> Bool {
        guard state.status.isOpen, let open = state.open else { return false }
        switch kind {
        case .lap: return open.kind == .lap || state.nextStep == nil
        case .next: return open.kind == .step && state.nextStep != nil
        case .pause: return state.status == .running
        }
    }

    /// §2.2: the latest instant a tap of `kind` at an earlier instant could change the meaning
    /// of. `state` is the fold of `events`; `alertFloor` (pause only) is the latest instant at or
    /// before now of the open segment's alerts (`RunAlertPlan.alertFloor`).
    public static func floor(_ kind: Kind, state: RunState, events: [RunEvent], alertFloor: Int? = nil) -> Int {
        var byId: [String: RunEvent] = [:]
        for e in events { byId[e.id.lowercased()] = e }
        var floor = state.startedAt
        for (id, effect) in state.effects {
            guard let e = byId[id], constrains(kind, e, effect, byId) else { continue }
            floor = max(floor, e.at)
        }
        if kind == .pause, let alertFloor { floor = max(floor, alertFloor) }
        return floor
    }

    private static func constrains(_ kind: Kind, _ e: RunEvent, _ effect: RunEffect, _ byId: [String: RunEvent])
        -> Bool
    {
        switch (kind, effect) {
        case (.lap, .applied), (.next, .applied):
            switch e.type {
            case .next, .lap, .skip, .reopen: return true
            case .remove:  // a removed lap's ghost window ends at the remove
                return byId[(e.target ?? "").lowercased()]?.type == .lap
            default: return false
            }
        case (.lap, .void(let reason)), (.next, .void(let reason)):
            return [.next, .lap, .skip].contains(e.type) && segmentVoid.contains(reason)
        case (.pause, .applied):
            return [.pause, .resume, .reopen].contains(e.type)
        case (.pause, .void(let reason)):
            return [.pause, .resume].contains(e.type) && pauseVoid.contains(reason)
        }
    }

    /// §2.2: `floor + 1 ms ... min(now, start + 7 days)`, both inclusive, or nil when it is empty
    /// or `kind` isn't offered. `now` is the stamp a plain tap would get.
    public static func range(
        _ kind: Kind, state: RunState, events: [RunEvent], now: Int, alertFloor: Int? = nil
    ) -> ClosedRange<Int>? {
        guard offered(kind, state) else { return nil }
        let lo = floor(kind, state: state, events: events, alertFloor: alertFloor) + 1
        let hi = min(now, state.startedAt + RunFold.maxRunMs)
        return lo <= hi ? lo...hi : nil
    }

    /// The tap a backdated `kind` at `at` sends: `seg` is the open segment's index (§2.3).
    public static func candidate(_ kind: Kind, id: String, at: Int, state: RunState) -> RunEvent {
        RunEvent(id: id, type: kind.eventType, at: at, seg: kind == .pause ? nil : state.open?.index)
    }

    /// §2.2's no-change check of `tap` (a lap, next or pause) against the local view `events` (in
    /// arrival order). Conditions 1 to 6, in order; the first that fails is the result.
    /// `bounded: false` skips condition 2 (the range), so the vectors can show what an instant at
    /// or below the floor would change.
    ///
    /// Throws `RunFold.FoldError.missingStart` when the run's start isn't among `events`.
    public static func check(
        runId: String, timer: TopicTimer, events: [RunEvent], tap: RunEvent, now: Int, alertFloor: Int? = nil,
        bounded: Bool = true
    ) throws -> Check {
        guard let kind = Kind(rawValue: tap.type.rawValue) else { preconditionFailure("not backdatable: \(tap.type)") }
        let before = try RunFold.fold(runId: runId, timer: timer, events: events)
        guard offered(kind, before) else { return Check(.notOffered) }
        if bounded {
            guard let bounds = range(kind, state: before, events: events, now: now, alertFloor: alertFloor),
                bounds.contains(tap.at)
            else { return Check(.range) }
        }
        let after = try RunFold.fold(runId: runId, timer: timer, events: events + [tap])
        guard after.effects[tap.id.lowercased()] == .applied else { return Check(.notApplied) }
        for id in effectsOrder(events) {
            guard let was = before.effects[id] else { continue }
            if after.effects[id] != was { return Check(.effectChanged, eventId: id) }
        }
        guard segmentsKept(kind, before, after, tap) else { return Check(.segmentOwner) }
        guard after.pauses == before.pauses,
            after.pausedSince == (kind == .pause ? tap.at : before.pausedSince)
        else { return Check(.pauseOwner) }
        return .ok
    }

    /// The order the reference's fold records effects in (so `effectChanged` names the same
    /// event): pass 1's own verdicts (start, stop, discard, reopen, remove) in arrival order,
    /// then the taps in pass 2's time order.
    static func effectsOrder(_ events: [RunEvent]) -> [String] {
        var seen: Set<String> = []
        var arrival: [String] = []
        var taps: [RunEvent] = []
        for e in events where seen.insert(e.id.lowercased()).inserted {
            switch e.type {
            case .finish: continue
            case .next, .lap, .skip, .pause, .resume: taps.append(e)
            default: arrival.append(e.id.lowercased())
            }
        }
        return arrival + RunFold.timeOrdered(taps).map { $0.id.lowercased() }
    }

    /// What the sheet shows for a backdated `kind` at `at` (lap-move.md §4.1): the title's
    /// subtitle ("Start Rest 2") and the preview line ("Lap 1 would be 2:10 → Rest 2 0:30").
    public struct Preview: Sendable, Hashable {
        /// What the tap opens: "Start Rest 2", "Start Breakfast"; "Pause Run 1" for a pause.
        public var subtitle: String
        /// The open segment's time once the tap closes it at `at`, and the new one's at `now`;
        /// for a pause, the segment's active time and the paused time it gains.
        public var line: String
    }

    /// The sheet's subtitle and preview line, from the fold of `events` plus the candidate at
    /// `at`, with the clocks read at `now` (the frozen anchor). Nil when the fold fails or the
    /// candidate leaves no open segment.
    public static func preview(
        _ kind: Kind, runId: String, timer: TopicTimer, events: [RunEvent], at: Int, now: Int
    ) -> Preview? {
        guard let before = try? RunFold.fold(runId: runId, timer: timer, events: events), let was = before.open
        else { return nil }
        let tap = candidate(kind, id: "00000000-0000-4000-8000-00000000ba5e", at: at, state: before)
        guard let after = try? RunFold.fold(runId: runId, timer: timer, events: events + [tap]), let open = after.open
        else { return nil }
        let format = DurationFormat.format
        if kind == .pause {
            let active = RunPresentation.segmentMs(after, now: now)
            return Preview(
                subtitle: "Pause \(was.label)",
                line: "\(was.label) would be \(format(active)) · paused \(format(max(0, now - at)))")
        }
        let closed = after.segments.count > before.segments.count ? after.segments.last : nil
        let closing = closed.map { "\($0.label) would be \(format($0.activeMs))" } ?? was.label
        return Preview(
            subtitle: "Start \(open.label)",
            line: "\(closing) → \(open.label) \(format(RunPresentation.segmentMs(after, now: now)))")
    }

    /// A closed segment's identity and boundaries, not its paused time (a backdated pause changes
    /// that on purpose).
    private struct Bounds: Equatable {
        var eventId: String?
        var openedBy: RunOpenedBy?
        var startedAt: Int
        var endedAt: Int

        init(_ s: RunSegment) {
            (eventId, openedBy, startedAt, endedAt) = (s.eventId, s.openedBy, s.startedAt, s.endedAt)
        }
    }

    /// §2.2 condition 5.
    private static func segmentsKept(_ kind: Kind, _ before: RunState, _ after: RunState, _ tap: RunEvent) -> Bool {
        guard let was = before.open, let now = after.open else { return false }
        let old = before.segments.map(Bounds.init)
        let new = after.segments.map(Bounds.init)
        if kind == .pause {
            return new == old && now.index == was.index && now.startedAt == was.startedAt
        }
        guard new.count == old.count + 1, Array(new.prefix(old.count)) == old, let split = after.segments.last else {
            return false
        }
        return split.startedAt == was.startedAt && split.endedAt == tap.at && now.index == was.index + 1
            && now.startedAt == tap.at
    }
}

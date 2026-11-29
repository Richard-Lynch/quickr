import Foundation
import QuickrCore

/// Backdated taps over the local view (lap-move.md §2.2, §2.3): the sheet's range and the
/// writer's check read the same events the local fold uses (the server's, then the queued ones).
extension LocalRun {
    /// The local view folded for a backdated tap, with its timer: nil when the pinned version
    /// isn't stored here (the fold would use the wrong steps), the run is "resuming" from its
    /// entry, or the fold fails. Nothing can be backdated then.
    func backdateView() -> (state: RunState, timer: TopicTimer)? {
        guard !resuming, let timer, let state = try? RunFold.fold(runId: id, timer: timer, events: events) else {
            return nil
        }
        return (state, timer)
    }

    /// Pause at…'s `alert_floor` (lap-move.md §2.4 "Alerts [ios]"); nil for a lap or next.
    static func alertFloor(_ kind: RunBackdate.Kind, _ state: RunState, _ timer: TopicTimer, now: Int) -> Int? {
        kind == .pause ? RunAlertPlan.alertFloor(state, timer: timer, nowMs: now) : nil
    }

    /// The instants a backdated `kind` may take now, `floor + 1 ms ... min(now, start + 7 days)`,
    /// or nil when it is empty or `kind` isn't offered. `serverNow` is device now plus the
    /// server offset; `now` is then the stamp a plain tap would get (`RunClock.stamp`).
    public func backdateRange(_ kind: RunBackdate.Kind, serverNow: Int) -> ClosedRange<Int>? {
        guard let (state, timer) = backdateView() else { return nil }
        let now = backdateNow(serverNow: serverNow)
        return RunBackdate.range(
            kind, state: state, events: events, now: now, alertFloor: Self.alertFloor(kind, state, timer, now: now))
    }

    /// The stamp a plain tap would get at `serverNow`: the sheet's anchor (lap-move.md §2.3).
    public func backdateNow(serverNow: Int) -> Int { RunClock.clamp(serverNow, after: ats.max()) }

    /// Whether "…earlier" for `kind` is enabled now: the range holds an instant before the anchor
    /// (`backdateNow`, the plain tap's own stamp). A one-instant range under the seven-day cap
    /// counts; a range of the anchor alone doesn't (nothing to backdate). The PWA's
    /// `backdateWindow` decides alike.
    public func canBackdate(_ kind: RunBackdate.Kind, serverNow: Int) -> Bool {
        guard let range = backdateRange(kind, serverNow: serverNow) else { return false }
        return range.lowerBound < backdateNow(serverNow: serverNow)
    }

    /// The sheet's subtitle and preview line for a backdated `kind` at `at`, the clocks read at
    /// `now` (lap-move.md §4.1).
    public func backdatePreview(_ kind: RunBackdate.Kind, at: Int, now: Int) -> RunBackdate.Preview? {
        guard let (_, timer) = backdateView() else { return nil }
        return RunBackdate.preview(kind, runId: id, timer: timer, events: events, at: at, now: now)
    }

    /// The no-change check of a backdated `kind` at `at` (lap-move.md §2.2): the candidate when it
    /// passes. Throws `RunBackdate.Refused` otherwise.
    func backdateCheck(_ kind: RunBackdate.Kind, id: String, at: Int, now: Int) throws -> RunEvent {
        guard let (state, timer) = backdateView() else { throw RunBackdate.Refused(.notOffered, runOpen: isOpen) }
        let candidate = RunBackdate.candidate(kind, id: id, at: at, state: state)
        let alertFloor = Self.alertFloor(kind, state, timer, now: now)
        let check = try RunBackdate.check(
            runId: self.id, timer: timer, events: events, tap: candidate, now: now, alertFloor: alertFloor)
        if let failure = check.failure {
            throw RunBackdate.Refused(
                failure, eventId: check.eventId, runOpen: state.status.isOpen,
                range: RunBackdate.range(kind, state: state, events: events, now: now, alertFloor: alertFloor))
        }
        return candidate
    }
}

extension RunTapType {
    /// The tap a backdated `kind` is.
    public init(_ kind: RunBackdate.Kind) {
        switch kind {
        case .lap: self = .lap
        case .next: self = .next
        case .pause: self = .pause
        }
    }
}

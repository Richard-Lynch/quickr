import Foundation
import QuickrCore

/// Run alerts (timers2.md §9.1): the lap/step alerts of an open run, delivered as local
/// notifications. The planner (`RunAlertPlan`) is here, the scheduler in `RunAlertScheduler`;
/// both read the one constant below, so the OQ-6 fallback is a single-line change.
public enum RunAlerts {
    /// timers2.md §9.1 / OQ-6 rider: `.timeSensitive` needs the entitlement in `ios/project.yml`
    /// (T2-M1 block) and the capability on the App ID; flip to `.active` if `v0.4.0-rc1` fails to sign.
    public static let interruptionLevel: NotificationInterruptionLevel = .timeSensitive

    /// The `quickr.kind` of a run alert.
    public static let kind = "alert"
    /// Every run alert's identifier starts with this.
    public static let identifierPrefix = "quickr.alert."

    /// The prefix of one run's alerts: `quickr.alert.{run_id}.`
    public static func identifierPrefix(runId: String) -> String { "\(identifierPrefix)\(runId.lowercased())." }

    /// One alert's identifier, `quickr.alert.{run_id}.{opener_id}.{alert_key}`: the run, the event
    /// that opened its segment (the run's id for segment 0, opened by its start) and the alert's
    /// key. A move retimes a segment but keeps its opener, so this is also the alert's key in the
    /// fired record (lap-move.md §3.6), never `seg_started_at`.
    public static func identifier(runId: String, openerId: String, alertKey: String) -> String {
        "\(identifierPrefix(runId: runId))\(openerId.lowercased()).\(alertKey)"
    }
}

/// The pure planner (timers2.md §9.1): what a run's pending alerts should be now.
public enum RunAlertPlan {
    /// At most this many pending per run (iOS keeps 64 pending requests per app).
    public static let maxPerRun = 8

    /// For the **open segment** only: the alerts of its step or lap type whose instant
    /// `seg_started_at + paused_overlap_so_far + at_ms` is after `now`, earliest first (then in
    /// their order), at most `maxPerRun`. None while paused or once the run isn't open, none for an
    /// alert the server hasn't evaluated (`at_ms` nil), and none `fired` already (lap-move.md §3.6:
    /// a move or a backdated pause that puts a fired alert's instant back in the future doesn't
    /// fire it again).
    ///
    /// - Parameters:
    ///   - now: this device's clock.
    ///   - serverOffsetMs: the store's `server_offset_ms`: run instants are on the server's clock,
    ///     `fireAt` on this device's.
    ///   - topicName: the title.
    ///   - serverId: the run's server, for `quickr.server_id`.
    public static func requests(
        run: LocalRun, timer: TopicTimer, now: Date, serverOffsetMs: Int = 0, topicName: String, serverId: String,
        fired: Set<String> = []
    ) -> [LocalNotificationRequest] {
        let state = run.state
        guard run.isOpen, let open = state.open, let opener = openerId(run, timer: timer) else { return [] }
        let nowMs = RunInstant.milliseconds(now) + serverOffsetMs
        let runId = run.id.lowercased()
        let topicId = run.topicId.wireString
        return instants(state, timer: timer, nowMs: nowMs)
            .filter { $0.at > nowMs }
            .map { (at: $0.at, index: $0.index, alert: $0.alert, id: RunAlerts.identifier(
                runId: runId, openerId: opener, alertKey: $0.alert.key)) }
            .filter { !fired.contains($0.id) }
            .sorted { ($0.at, $0.index) < ($1.at, $1.index) }
            .prefix(maxPerRun)
            .map { at, _, alert, id in
                let fireAtMs = at - serverOffsetMs
                return LocalNotificationRequest(
                    id: id,
                    title: topicName, body: "\(alert.label) · \(open.label)", threadIdentifier: "topic-\(topicId)",
                    quickr: QuickrNotificationInfo(
                        kind: RunAlerts.kind, origin: .local, serverId: serverId.lowercased(), topicId: topicId,
                        runId: runId, alertLabel: alert.label, fireAtMs: fireAtMs, serverFireAtMs: at),
                    sound: true, fireAt: Date(timeIntervalSince1970: TimeInterval(fireAtMs) / 1000),
                    interruptionLevel: RunAlerts.interruptionLevel)
            }
    }

    /// lap-move.md §3.6: the identifiers of the open segment's alerts whose instant, computed as
    /// `requests` computes it, is at or before `now`: they have fired (or, after a backdated tap
    /// or a move earlier, would fire late), so they go into the fired record and are never
    /// planned again for this segment. None while paused or once the run isn't open.
    public static func passed(run: LocalRun, timer: TopicTimer, now: Date, serverOffsetMs: Int = 0) -> [String] {
        guard run.isOpen, run.state.open != nil, let opener = openerId(run, timer: timer) else { return [] }
        let nowMs = RunInstant.milliseconds(now) + serverOffsetMs
        return instants(run.state, timer: timer, nowMs: nowMs).filter { $0.at <= nowMs }.map {
            RunAlerts.identifier(runId: run.id, openerId: opener, alertKey: $0.alert.key)
        }
    }

    /// The event that opened `run`'s open segment (`RunFold.openerId`), from the view's events.
    /// A run "resuming" from its entry has no events to fold (timers2.md §5.3): its segment is
    /// keyed by index (`seg{n}`) until the ack brings the server's events. The pass after the ack
    /// records what has passed under the new key (`passed`) before it plans, so nothing fires
    /// twice across the switch.
    static func openerId(_ run: LocalRun, timer: TopicTimer) -> String? {
        if let id = (try? RunFold.openerId(runId: run.id, timer: timer, events: run.events)) ?? nil { return id }
        return run.state.open.map { "seg\($0.index)" }
    }

    /// The open segment's evaluated alerts (`at_ms` set), each at `seg_started_at +
    /// paused_overlap_so_far + at_ms` with its position in the timer's list. None while paused or
    /// with no open segment.
    static func instants(_ state: RunState, timer: TopicTimer, nowMs: Int)
        -> [(at: Int, index: Int, alert: TopicTimer.Alert)]
    {
        guard let open = state.open, state.pausedSince == nil else { return [] }
        // The segment's closed pauses so far; none can start after now, so this is stable.
        let to = max(nowMs, open.startedAt)
        let paused = state.pauses.reduce(0) { sum, pause in
            sum + max(0, min(pause.end, to) - max(pause.start, open.startedAt))
        }
        return timer.alerts(step: open.step, lapType: open.lapType).enumerated()
            .compactMap { index, alert in alert.atMs.map { (open.startedAt + paused + $0, index, alert) } }
    }
}

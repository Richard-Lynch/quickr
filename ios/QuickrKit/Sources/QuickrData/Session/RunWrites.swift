import Foundation
import GRDB
import QuickrCore

/// A tap on a run (every event but `start`, timers.md §3.2; `reopen` and `remove` name a
/// `target`, timers2.md §3).
public enum RunTapType: String, Sendable, Hashable, CaseIterable {
    case next, lap, skip, pause, resume, stop, finish, discard, reopen, remove
}

/// What the user saw when they tapped: the open segment, the step a Skip names, and whether the
/// run was paused (and by which pause). A tap whose target has moved since (a double tap read
/// after the first was queued) is dropped, as the fold would void it (`stale`, `already_paused`,
/// `not_paused`, §4.2). Stop, discard, finish, reopen and remove don't use it: their repeats are
/// void (`already_closed`, `not_stopped`, `no_target`) or idempotent.
public struct RunTapExpect: Sendable, Hashable {
    public var seg: Int?
    public var step: String?
    public var paused: Bool
    public var pauseId: String?

    public init(seg: Int?, step: String?, paused: Bool, pauseId: String?) {
        self.seg = seg
        self.step = step
        self.paused = paused
        self.pauseId = pauseId
    }

    /// What a screen showing `run` shows: the open segment, the step a Skip would name, and the
    /// pause a Resume would end.
    public init(_ run: LocalRun) {
        let open = run.state.open
        self.init(
            seg: open?.index, step: open?.kind == .step ? open?.step : run.state.nextStep,
            paused: run.state.pausedSince != nil, pauseId: run.openPauseId)
    }
}

/// Where a tap's `seg`, `step` and `pause_id` come from.
public enum RunTapTarget: Sendable, Hashable {
    /// The run's state in the local view, at the tap.
    case current
    /// The local view, unless the target moved since the user saw it (`RunTapExpect`): then
    /// nothing is enqueued. The app's run screen and tile.
    case expect(RunTapExpect)
    /// What a surface with its own copy of the state showed (a Live Activity's or a widget's
    /// content state, timers.md §10.3): sent as is, and a stale one is void on the server and in
    /// the fold. A nil field falls back to the local view.
    case shown(seg: Int?, step: String?, pauseId: String?)
    /// A remove's `target` (timers2.md §3.4): the id of the pause, lap or reopened stop to remove,
    /// from the run's events or its entry's timing (`TimingPause.id`, `TimingSegment.event_id`).
    /// Any other tap ignores it (`.current`).
    case event(String)
}

/// A move refused before anything was enqueued (`RunWrites.move`, lap-move.md §3.5).
public struct RunMoveRefused: Error, Sendable, Hashable {
    public enum Reason: Sendable, Hashable {
        /// The target isn't a boundary or pause edge a move can retime here now (a gap's edge, the
        /// run's start or stop, an edited or unknown run).
        case noTarget
        /// `to` is outside the target's window now (the view changed since the sheet opened).
        case outOfRange
        /// An entry whose run's events aren't here (`EntryMoveAvailability.connectToMove`).
        case needsEvents
    }

    public var reason: Reason
    /// The target's range now (`RunMoveTarget.range(now:)`), for `.outOfRange`.
    public var range: ClosedRange<Int>?

    public init(_ reason: Reason, range: ClosedRange<Int>? = nil) {
        self.reason = reason
        self.range = range
    }
}

/// What a start did.
public struct RunStartResult: Sendable, Hashable {
    /// The run the tap went to: the new one, or the topic's open run. For a given id that was
    /// already known it is that id, which may now be an entry's (the run stopped) or an alias.
    public var runId: String
    /// The queued start; nil when nothing was enqueued: the topic already had an open run here
    /// (the tap routes to it, timers.md §4.5), or the given id was already known (a reminder
    /// already started, §10.2).
    public var item: OutboxItem?

    public var started: Bool { item != nil }
}

/// What Auto did (timers2.md §10, the Auto rule): idle → Start; then, when the timer has lap
/// types, the on-screen primary (Next while a named step remains and a step is open, else Lap);
/// without lap types v1's (Next while a named step remains, otherwise Stop).
public enum RunAutoResult: Sendable, Hashable {
    case started(RunStartResult)
    /// The tap on the open run, and what it enqueued (nil: nothing).
    case tapped(RunTapType, runId: String, OutboxEnqueueResult?)
}

/// The write façade for runs, used by every surface (the app, widgets, Controls, the Action button,
/// Siri, the notification Start; timers.md §8.1, §8.3): each call is one `run.event` outbox item,
/// committed in one `IMMEDIATE` transaction, so taps from every process are serialised by the
/// store and each reads the local view as the one before it left it. It needs no sender: the
/// caller flushes (or not) on its own.
///
/// - **Time (§5.1).** The tap's device time is read when the call is made, before waiting for the
///   transaction, so a tap is never stamped late behind a flush or another tap. Inside, `at` =
///   that time + `sync_state.server_offset_ms`, clamped to just after the latest `at` the run has
///   here (`max(at, latest + 1)`, its queued and failed items included), so a device's own taps
///   stay in order.
/// - **One start per topic (§4.5).** A start for a topic whose local view has an open run enqueues
///   nothing and routes to that run; a start with a given id (a reminder's) that this store
///   already knows (an item, a run or alias, a tombstone, or an entry with that id) enqueues
///   nothing either.
/// - **Targets.** `seg`, `step` and `pause_id` come from the local view, which includes every
///   earlier queued tap (`RunTapTarget`). A reopen's `target` is the run's terminal stop; a
///   remove's is the event `RunTapTarget.event` names (timers2.md §3.4). A run not in the view
///   (it stopped and its marker closed it here, after a relaunch, or it ran on another device)
///   is reopened or removed from its entry's timing ids (§5.3; `target: null` from a pre-v2
///   timing, A12).
/// - **One open run per topic (A15).** A reopen while the topic has another open run here
///   enqueues nothing (the server would answer 409 `conflict`, terminal, and the intent would be
///   lost without a notice).
/// - **`device`** (§3.2, §10.3) is stamped on every event.
///
/// Errors: `StoreError.retired` if the store was reset; GRDB's.
public struct RunWrites: Sendable {
    public let store: LocalStore
    public let origin: OutboxOrigin
    /// The `device` of every event: this device's APNs token, and whether it shows the run's
    /// Live Activity locally. Nil sends none (no token yet).
    public var device: @Sendable () async -> RunEventInDTO.Device?
    /// The device clock, epoch milliseconds.
    public var now: @Sendable () -> Int

    public init(
        store: LocalStore, origin: OutboxOrigin,
        device: @escaping @Sendable () async -> RunEventInDTO.Device? = { nil },
        now: (@Sendable () -> Int)? = nil
    ) {
        self.store = store
        self.origin = origin
        self.device = device
        self.now = now ?? { [wall = store.wallClock] in RunInstant.milliseconds(wall.now()) }
    }

    // MARK: - Start

    /// Starts a run of `topic` pinned to `version`, unless the topic already has an open run here.
    /// `id` is the run id (a reminder's Start derives it from the slot, §10.2); a new one by
    /// default.
    @discardableResult
    public func start(topic: TopicRef, version: Int, id: UUID? = nil, meta: [String: String]? = nil) async throws
        -> RunStartResult
    {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            try Self.start(
                db, topic: topic, version: version, id: id, meta: meta, tapAt: tapAt, device: device, origin: origin,
                now: now, wall: wall)
        }
    }

    // MARK: - Taps

    /// One tap on the run `runId` routes to (its id or an alias). Nil when nothing was enqueued:
    /// the run isn't in the local view (except for a finish, a reopen and a remove, below), its
    /// state has no target for the tap (no open segment, no step to skip, no pause to resume, a
    /// finish of a run that hasn't stopped, a reopen of a run that isn't stopped or finishing, a
    /// remove whose target isn't the run's), or with `.expect` the target moved. A finish of a run
    /// that left the view (it stopped, so its entry exists) is still enqueued: the server applies
    /// or voids it (§3.6); a reopen or remove of one goes by its entry (timers2.md §5.3). A
    /// discard of a run the server never saw drops the run's items instead (K6, `.cancelled`),
    /// unless a reopen is queued (A8).
    ///
    /// `id` and `stamp` (run-epic.md §3.2, `RunActions.prepare` and `commit`): the event's id and
    /// its `at` as fixed on touch-down, instead of a fresh id and the clamp of the device time
    /// (the stamp is still kept after the run's latest `at` here). The spec names the second
    /// `at`, which is the backdated instant's label here already.
    ///
    /// `at` makes a **backdated** lap, next or pause (lap-move.md §2.3): the event is stamped at
    /// `at` (server clock, epoch ms) instead of the clamp, after the no-change check
    /// (`RunBackdate.check`) against the local view, the same events the local fold uses (the
    /// server's and the queued ones), with `now` the stamp a plain tap would get. Its `seg` is the
    /// open segment's index. Throws `RunBackdate.Refused` when the check fails, the kind can't be
    /// backdated, or the run has no target for it, and enqueues nothing then.
    ///
    /// `lapType` (run-epic.md §1.2): the type a `lap` opens, sent as `lap_type`; nil rotates.
    /// `gap` (§1.6): `.active` makes a `reopen` Carry on (`gap: "active"`); nil or `.pause` sends
    /// none, today's resume. Any other tap ignores both.
    @discardableResult
    public func tap(
        _ type: RunTapType, runId: String, target: RunTapTarget = .current, answers: [String: AnswerValue]? = nil,
        notes: String? = nil, meta: [String: String]? = nil, at backdated: Int? = nil, id: String? = nil,
        stamp: Int? = nil, lapType: String? = nil, gap: RunReopenGap? = nil
    ) async throws -> OutboxEnqueueResult? {
        let tapAt = now()
        let device = await device()
        let origin = origin
        let body = Body(
            answers: answers, notes: notes, meta: meta, lapType: type == .lap ? lapType : nil,
            gap: type == .reopen && gap == .active ? gap : nil)
        return try await write { db, now, wall in
            let runs = try RunOverlay.localRuns(db)
            guard let run = runs.first(where: { $0.answers(to: runId) }) else {
                if backdated != nil { throw RunBackdate.Refused(.notOffered) }
                switch type {
                case .finish:
                    return try Self.finishClosed(
                        db, runId: runId.lowercased(), body: body, tapAt: tapAt, device: device, origin: origin,
                        now: now, wall: wall)
                case .reopen, .remove:
                    return try Self.fromEntry(
                        db, type, runId: runId.lowercased(), target: target, runs: runs, gap: body.gap, tapAt: tapAt,
                        device: device, origin: origin, now: now, wall: wall)
                default:
                    return nil
                }
            }
            if type == .reopen, runs.contains(where: { $0.topicId == run.topicId && $0.isOpen && $0.id != run.id }) {
                return nil
            }
            return try Self.tap(
                db, type, run: run, target: target, body: body, tapAt: tapAt, device: device, origin: origin,
                now: now, wall: wall, backdated: backdated, id: id, stamp: stamp)
        }
    }

    /// A backdated `kind` at `at` on the run `runId` routes to (lap-move.md §2.3): `tap(_:at:)`.
    @discardableResult
    public func backdate(_ kind: RunBackdate.Kind, runId: String, at: Int) async throws -> OutboxEnqueueResult? {
        try await tap(RunTapType(kind), runId: runId, at: at)
    }

    /// Moves a boundary or pause edge (`target`, the event a `RunMoveTarget` names) of the run
    /// `runId` routes to, to `to` (server clock, epoch ms; lap-move.md §3.2, §3.5): one `move`
    /// item. A live run (in the view) is judged against its view's fold v5, so the queued move
    /// shows at once; an entry's run against the cached getRun's events and the queued ones
    /// (`RunOverlay.entryRun`), and its entry is re-projected until the ack. `to` must be inside
    /// the target's window and no later than the move's own stamp (`RunMoveTarget.accepts`). The
    /// item waits for the queued item its target names and for a pending reopen of the run
    /// (`OutboxScope`), and is never coalesced. Throws `RunMoveRefused` and enqueues nothing
    /// otherwise.
    @discardableResult
    public func move(runId: String, target: String, to: Int) async throws -> OutboxEnqueueResult {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            if try StoreFence.isRetired(db) { throw StoreError.retired }
            let targetId = target.lowercased()
            let ats: [Int]
            let targets: [RunMoveTarget]
            let topic: TopicRef?
            let routed: String
            if let run = try RunOverlay.localRuns(db).first(where: { $0.answers(to: runId) }) {
                guard !run.resuming else { throw RunMoveRefused(.noTarget) }
                ats = try Self.ats(db, run)
                targets = run.moveTargets()
                topic = try run.topic ?? Self.topicRef(db, run.topicId.wireString)
                routed = run.id
            } else {
                switch try RunOverlay.entryRun(db, id: runId) {
                case .unavailable: throw RunMoveRefused(.noTarget)
                case .needsEvents: throw RunMoveRefused(.needsEvents)
                case .ready(let entryRun):
                    ats = entryRun.events.map(\.at)
                    targets = try RunFold.moveTargets(runId: runId, timer: entryRun.timer, events: entryRun.events)
                    topic = try Self.topicRef(db, entryRun.topicId)
                    routed = runId.lowercased()
                }
            }
            guard let moving = targets.target(id: targetId), let topic else { throw RunMoveRefused(.noTarget) }
            let at = try Self.stamp(db, tapAt, ats: ats)
            guard moving.accepts(to, stampedAt: at) else {
                throw RunMoveRefused(.outOfRange, range: moving.range(now: at))
            }
            let event = RunEventInDTO(
                id: UUID().wireString, type: RunEventType.move.rawValue, at: RunInstant.format(at), target: targetId,
                to: RunInstant.format(to), device: device)
            // run-epic.md §1.9: a move of the start, the stop or a mark needs level 4; the body
            // alone doesn't say which edge its target is.
            let level: Int?
            switch moving.edge {
            case .runStart, .runEnd, .mark: level = 4
            default: level = nil
            }
            return try Self.enqueue(
                db, event, topic: topic, runId: routed, origin: origin, now: now, wall: wall, needsLevel: level)
        }
    }

    /// Reopens the run `runId` routes to (timers2.md §3.4): its terminal stop is the target. From
    /// its entry when the run isn't in the view (§5.3). `gap: .active` is Carry on (run-epic.md
    /// §1.6): the time since the stop is the lap's own, no pause.
    @discardableResult
    public func reopen(runId: String, gap: RunReopenGap? = nil) async throws -> OutboxEnqueueResult? {
        try await tap(.reopen, runId: runId, gap: gap)
    }

    /// A time marker on the run `runId` routes to (run-epic.md §1.3): one `mark` item. `at` nil
    /// marks the tap's own stamp; otherwise the marked (backdated) instant, server clock, which
    /// must be after the run's start and no later than that stamp. `kind` isn't sent (the server
    /// reads none as a plain mark). Nil when nothing was enqueued: the run isn't in the local view
    /// (a mark on a closed run known only by its entry isn't written here), it is "resuming" or
    /// discarded, or `at` is out of range.
    @discardableResult
    public func mark(runId: String, at marked: Int? = nil, label: String? = nil) async throws -> OutboxEnqueueResult? {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            if try StoreFence.isRetired(db) { throw StoreError.retired }
            guard let run = try RunOverlay.localRuns(db).first(where: { $0.answers(to: runId) }), !run.resuming,
                run.status != .discarded, let topic = try run.topic ?? Self.topicRef(db, run.topicId.wireString)
            else { return nil }
            let stamp = try Self.stamp(db, tapAt, ats: try Self.ats(db, run))
            if let marked, marked <= run.state.startedAt || marked > stamp { return nil }
            let event = RunEventInDTO(
                id: UUID().wireString, type: RunEventType.mark.rawValue, at: RunInstant.format(marked ?? stamp),
                label: label, device: device)
            return try Self.enqueue(db, event, topic: topic, runId: run.id, origin: origin, now: now, wall: wall)
        }
    }

    /// Flags the segment `target` opened as bad data, or clears the flag (run-epic.md §1.4): one
    /// `exclude` item. `target` is the `lap` or `next` event that opened the segment, or the run
    /// id for the first one. A run in the view is judged by its events; one that isn't (it
    /// stopped), by its entry's timing: the target must be one of the segments' `event_id`s or the
    /// run id. The item waits for the queued item its target names (`OutboxScope`). Nil when
    /// nothing was enqueued: no such target, a "resuming" or discarded run, or an **edited**
    /// timing (the server would void it `run_edited`; the flag is then toggled with Edit times).
    @discardableResult
    public func exclude(runId: String, target: String, excluded: Bool) async throws -> OutboxEnqueueResult? {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            if try StoreFence.isRetired(db) { throw StoreError.retired }
            let targetId = target.lowercased()
            let ats: [Int]
            let topic: TopicRef?
            let routed: String
            if let run = try RunOverlay.localRuns(db).first(where: { $0.answers(to: runId) }) {
                let openers: Set<RunEventType> = [.start, .next, .lap]
                guard !run.resuming, run.status != .discarded, run.server?.edited != true,
                    targetId == run.id
                        || run.events.contains(where: { $0.id.lowercased() == targetId && openers.contains($0.type) })
                else { return nil }
                ats = try Self.ats(db, run)
                topic = try run.topic ?? Self.topicRef(db, run.topicId.wireString)
                routed = run.id
            } else {
                routed = runId.lowercased()
                guard let stored = try RunOverlay.storedEntry(db, id: routed), let timing = stored.timing,
                    !timing.edited,
                    targetId == routed
                        || timing.segments.contains(where: { $0.eventId?.lowercased() == targetId })
                else { return nil }
                ats = [timing.endedAt]
                topic = try Self.topicRef(db, stored.topicId)
            }
            guard let topic else { return nil }
            let event = RunEventInDTO(
                id: UUID().wireString, type: RunEventType.exclude.rawValue,
                at: RunInstant.format(try Self.stamp(db, tapAt, ats: ats)), target: targetId, excluded: excluded,
                device: device)
            return try Self.enqueue(db, event, topic: topic, runId: routed, origin: origin, now: now, wall: wall)
        }
    }

    /// Starts a run of `topic` pinned to its current version as stored here (the hold pad's press
    /// on an idle topic, run-epic.md §2.9). Nil when the topic isn't here.
    @discardableResult
    public func startCurrent(topic: TopicRef) async throws -> RunStartResult? {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            guard
                let version = try Int.fetchOne(
                    db, sql: "SELECT current_version FROM topic WHERE id = ?", arguments: [topic.id.lowercased()])
            else { return nil }
            return try Self.start(
                db, topic: topic, version: version, id: nil, meta: nil, tapAt: tapAt, device: device, origin: origin,
                now: now, wall: wall)
        }
    }

    /// Removes a pause, a lap boundary or a reopened stop (`target`, an event id) of the run
    /// `runId` routes to, or of its entry's timing (timers2.md §3.4, §5.3).
    @discardableResult
    public func remove(runId: String, target: String) async throws -> OutboxEnqueueResult? {
        try await tap(.remove, runId: runId, target: .event(target))
    }

    @discardableResult
    public func next(runId: String, target: RunTapTarget = .current) async throws -> OutboxEnqueueResult? {
        try await tap(.next, runId: runId, target: target)
    }

    @discardableResult
    public func lap(runId: String, target: RunTapTarget = .current, lapType: String? = nil) async throws
        -> OutboxEnqueueResult?
    {
        try await tap(.lap, runId: runId, target: target, lapType: lapType)
    }

    @discardableResult
    public func skip(runId: String, target: RunTapTarget = .current) async throws -> OutboxEnqueueResult? {
        try await tap(.skip, runId: runId, target: target)
    }

    @discardableResult
    public func pause(runId: String, target: RunTapTarget = .current) async throws -> OutboxEnqueueResult? {
        try await tap(.pause, runId: runId, target: target)
    }

    @discardableResult
    public func resume(runId: String, target: RunTapTarget = .current) async throws -> OutboxEnqueueResult? {
        try await tap(.resume, runId: runId, target: target)
    }

    /// Ends the clock at the tap. Every surface stops without answers; the form sends them as
    /// `finish` (§3.6).
    @discardableResult
    public func stop(runId: String, answers: [String: AnswerValue]? = nil, notes: String? = nil) async throws
        -> OutboxEnqueueResult?
    {
        try await tap(.stop, runId: runId, answers: answers, notes: notes)
    }

    /// The run's answers (and notes), after its stop (§3.6).
    @discardableResult
    public func finish(runId: String, answers: [String: AnswerValue], notes: String? = nil) async throws
        -> OutboxEnqueueResult?
    {
        try await tap(.finish, runId: runId, answers: answers, notes: notes)
    }

    @discardableResult
    public func discard(runId: String) async throws -> OutboxEnqueueResult? {
        try await tap(.discard, runId: runId)
    }

    /// Auto (timers2.md §10, active-surfaces.md §5.3), in one transaction: no open run → Start;
    /// otherwise `autoTap`. A finishing run isn't open, so Auto starts a new run then (the
    /// finishing one keeps waiting for its answers).
    @discardableResult
    public func auto(topic: TopicRef, version: Int) async throws -> RunAutoResult {
        let tapAt = now()
        let device = await device()
        let origin = origin
        return try await write { db, now, wall in
            guard let run = try RunOverlay.openRun(db, topicId: topic.id) else {
                return .started(
                    try Self.start(
                        db, topic: topic, version: version, id: nil, meta: nil, tapAt: tapAt, device: device,
                        origin: origin, now: now, wall: wall))
            }
            let type = Self.autoTap(run)
            let result = try Self.tap(
                db, type, run: run, target: .current, body: Body(), tapAt: tapAt, device: device, origin: origin,
                now: now, wall: wall)
            return .tapped(type, runId: run.id, result)
        }
    }

    /// Auto's tap on an open run (timers2.md §10, the Auto rule; C9). The pinned version's steps
    /// aren't known here → Next (a step may remain: the primary button is a plain Next then).
    /// `timer.laps` non-empty → the on-screen primary: Lap when the open segment is a lap or no
    /// named step remains, else Next; Stop is never Auto. `timer.laps` empty → v1's Auto (§11.1):
    /// Next while a named step remains, otherwise Stop, so a stepless Control still stops the
    /// dishwasher.
    static func autoTap(_ run: LocalRun) -> RunTapType {
        guard run.steps != nil else { return .next }
        if let laps = run.timer?.laps, !laps.isEmpty {
            return run.state.open?.kind == .lap || run.state.nextStep == nil ? .lap : .next
        }
        return run.state.nextStep != nil ? .next : .stop
    }

    // MARK: - Transactions

    struct Body: Sendable {
        var answers: [String: AnswerValue]?
        var notes: String?
        var meta: [String: String]?
        /// A lap's named type and a reopen's gap (run-epic.md §1.2, §1.6); nil sends none.
        var lapType: String?
        var gap: RunReopenGap?
    }

    func write<T: Sendable>(
        _ body: @escaping @Sendable (Database, LeaseInstant, Date) throws -> T
    ) async throws -> T {
        let (clock, wallClock) = (store.leaseClock, store.wallClock)
        return try await store.writer.write { db in try body(db, clock.now(), wallClock.now()) }
    }

    static func start(
        _ db: Database, topic: TopicRef, version: Int, id: UUID?, meta: [String: String]?, tapAt: Int,
        device: RunEventInDTO.Device?, origin: OutboxOrigin, now: LeaseInstant, wall: Date
    ) throws -> RunStartResult {
        if try StoreFence.isRetired(db) { throw StoreError.retired }
        let runId = (id ?? UUID()).wireString
        if id != nil, try isKnown(db, runId: runId) { return RunStartResult(runId: runId, item: nil) }
        if let open = try RunOverlay.openRun(db, topicId: topic.id) { return RunStartResult(runId: open.id, item: nil) }
        let event = RunEventInDTO(
            id: runId, type: RunEventType.start.rawValue, at: RunInstant.format(try stamp(db, tapAt, ats: [])),
            topicId: topic.id, version: version, meta: meta, device: device)
        let item = NewOutboxItem(
            id: try .wire(runId, "run id"),
            payload: .runEvent(RunEventPayload(topic: topic, runId: runId, event: event)),
            origin: origin)
        guard case .appended(let queued) = try OutboxQueue.enqueue(db, item, holdFor: nil, now: now, wall: wall) else {
            throw OutboxError.notAllowed("a start is never coalesced")
        }
        return RunStartResult(runId: runId, item: queued)
    }

    /// The id is already used: an item with it (any state), a run or alias, a closed run's marker
    /// or a run tombstone, or an entry (or entry tombstone) with it. Runs and entries share one id
    /// space (§3.3).
    static func isKnown(_ db: Database, runId: String) throws -> Bool {
        try Bool.fetchOne(
            db,
            sql: """
                SELECT EXISTS (SELECT 1 FROM outbox_item WHERE id = ?)
                    OR EXISTS (SELECT 1 FROM run WHERE id = ?)
                    OR EXISTS (SELECT 1 FROM run_alias WHERE id = ?)
                    OR EXISTS (SELECT 1 FROM entry WHERE id = ?)
                    OR EXISTS (SELECT 1 FROM tombstone WHERE kind IN ('run', 'entry') AND id = ?)
                    OR EXISTS (SELECT 1 FROM run_closed WHERE id = ?)
                """,
            arguments: [runId, runId, runId, runId, runId, runId]) ?? false
    }

    static func tap(
        _ db: Database, _ type: RunTapType, run: LocalRun, target: RunTapTarget, body: Body, tapAt: Int,
        device: RunEventInDTO.Device?, origin: OutboxOrigin, now: LeaseInstant, wall: Date, backdated: Int? = nil,
        id given: String? = nil, stamp givenStamp: Int? = nil
    ) throws -> OutboxEnqueueResult? {
        if try StoreFence.isRetired(db) { throw StoreError.retired }
        let id = given?.lowercased() ?? UUID().wireString
        // lap-move.md §2.3: a backdated tap is checked against the local view first, with the
        // stamp a plain tap would get as its `now`; it throws when the check fails.
        var checked: RunEvent?
        if let backdated {
            guard let kind = RunBackdate.Kind(rawValue: type.rawValue) else {
                throw RunBackdate.Refused(.notOffered, runOpen: run.isOpen)
            }
            checked = try run.backdateCheck(
                kind, id: id, at: backdated, now: try stamp(db, tapAt, ats: try ats(db, run)))
        }
        guard var fields = Self.target(run, type, target) else {
            if backdated != nil { throw RunBackdate.Refused(.notOffered, runOpen: run.isOpen) }
            return nil
        }
        switch target {
        case .current, .event:
            break
        case .expect(let expect):
            if moved(run, type, fields, expect) { return nil }
        case .shown(let seg, let step, let pauseId):
            fields.seg = fields.seg == nil ? nil : seg ?? fields.seg
            fields.step = fields.step == nil ? nil : step ?? fields.step
            fields.pauseId = fields.pauseId == nil ? nil : pauseId ?? fields.pauseId
        }
        let topic = try run.topic ?? topicRef(db, run.topicId.wireString)
        guard let topic else { return nil }
        let carries = type == .stop || type == .finish
        var at = try stamp(db, tapAt, ats: try ats(db, run))
        // A prepared tap's stamp (run-epic.md §3.2), kept after the run's latest `at` like any.
        if let givenStamp { at = max(givenStamp, try ats(db, run).max().map { $0 + 1 } ?? givenStamp) }
        if let checked {
            // The chosen instant, and the open segment's index in the local view.
            fields.seg = checked.seg
            at = checked.at
        }
        let event = RunEventInDTO(
            id: id, type: type.rawValue,
            at: RunInstant.format(at), seg: fields.seg, step: fields.step,
            pauseId: fields.pauseId, target: fields.target, lapType: type == .lap ? body.lapType : nil,
            gap: type == .reopen ? body.gap?.rawValue : nil,
            answers: carries ? body.answers?.mapValues { WireAnswer($0) } : nil,
            notes: carries ? body.notes : nil, meta: body.meta, device: device)
        return try enqueue(db, event, topic: topic, runId: run.id, origin: origin, now: now, wall: wall)
    }

    /// A finish of a run that isn't in the view: it stopped, so its entry is here (§3.6). Nil when
    /// neither the entry nor its topic is.
    private static func finishClosed(
        _ db: Database, runId: String, body: Body, tapAt: Int, device: RunEventInDTO.Device?, origin: OutboxOrigin,
        now: LeaseInstant, wall: Date
    ) throws -> OutboxEnqueueResult? {
        if try StoreFence.isRetired(db) { throw StoreError.retired }
        guard
            let topicId = try String.fetchOne(db, sql: "SELECT topic_id FROM entry WHERE id = ?", arguments: [runId]),
            let topic = try topicRef(db, topicId)
        else { return nil }
        // A finish isn't folded: its `at` needs no clamp.
        let event = RunEventInDTO(
            id: UUID().wireString, type: RunEventType.finish.rawValue,
            at: RunInstant.format(try stamp(db, tapAt, ats: [])), answers: body.answers?.mapValues { WireAnswer($0) },
            notes: body.notes, meta: body.meta, device: device)
        return try enqueue(db, event, topic: topic, runId: runId, origin: origin, now: now, wall: wall)
    }

    /// A reopen or remove of a run that isn't in the view, from its entry (timers2.md §5.3): the
    /// targets are the timing's ids (a reopen's `terminal_id`, null on a pre-v2 timing, which the
    /// server resolves, A12; a remove's must be a lap's `event_id` or a pause's `id`). Its `at` is
    /// clamped after the entry's end. Nil when the entry (or its topic) isn't here, it isn't timed,
    /// the topic has an open run (a reopen, A15), or a remove names nothing of the timing.
    private static func fromEntry(
        _ db: Database, _ type: RunTapType, runId: String, target: RunTapTarget, runs: [LocalRun],
        gap: RunReopenGap? = nil, tapAt: Int, device: RunEventInDTO.Device?, origin: OutboxOrigin, now: LeaseInstant,
        wall: Date
    ) throws -> OutboxEnqueueResult? {
        if try StoreFence.isRetired(db) { throw StoreError.retired }
        guard let stored = try RunOverlay.storedEntry(db, id: runId), let timing = stored.timing,
            let topic = try topicRef(db, stored.topicId)
        else { return nil }
        let named: String?
        switch type {
        case .reopen:
            guard !runs.contains(where: { $0.topicId.wireString == topic.id.lowercased() && $0.isOpen }) else {
                return nil
            }
            named = timing.terminalId?.lowercased()
        case .remove:
            guard case .event(let id) = target, entryTargets(timing).contains(id.lowercased()) else { return nil }
            named = id.lowercased()
        default:
            return nil
        }
        let event = RunEventInDTO(
            id: UUID().wireString, type: type.rawValue,
            at: RunInstant.format(try stamp(db, tapAt, ats: [timing.endedAt])), target: named,
            gap: type == .reopen ? gap?.rawValue : nil, device: device)
        return try enqueue(db, event, topic: topic, runId: runId, origin: origin, now: now, wall: wall)
    }

    /// The ids a remove can name in an entry's timing (timers2.md §3.3, run-epic.md §1.3): the
    /// laps' `event_id`s, the pauses' `id`s (a reopened stop's gap pause carries the stop's) and
    /// the marks' ids.
    static func entryTargets(_ timing: Timing) -> Set<String> {
        let laps = timing.segments.filter { $0.openedBy == .lap }.compactMap(\.eventId)
        return Set((laps + timing.pauses.compactMap(\.id) + timing.marks.map(\.id)).map { $0.lowercased() })
    }

    private static func enqueue(
        _ db: Database, _ event: RunEventInDTO, topic: TopicRef, runId: String, origin: OutboxOrigin,
        now: LeaseInstant, wall: Date, needsLevel: Int? = nil
    ) throws -> OutboxEnqueueResult {
        let item = NewOutboxItem(
            id: try .wire(event.id, "event id"),
            payload: .runEvent(RunEventPayload(topic: topic, runId: runId, event: event, needsLevel: needsLevel)),
            origin: origin)
        return try OutboxQueue.enqueue(db, item, holdFor: nil, now: now, wall: wall)
    }

    /// `at` = the tap's device time + the store's offset, clamped after `ats` (§5.1).
    static func stamp(_ db: Database, _ tapAt: Int, ats: [Int]) throws -> Int {
        let offset = try Int.fetchOne(db, sql: "SELECT server_offset_ms FROM sync_state WHERE id = 1") ?? 0
        return RunClock.stamp(deviceNow: tapAt, offset: offset, runAts: ats)
    }

    /// Every `at` of the run here: its view's events, and its failed items too (they may be
    /// retried, and must stay in tap order).
    private static func ats(_ db: Database, _ run: LocalRun) throws -> [Int] {
        let ids = [run.id] + run.aliases
        let marks = ids.map { _ in "?" }.joined(separator: ",")
        let failed = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM outbox_item
                WHERE kind = 'run.event' AND state = 'failed' AND entity_id IN (\(marks))
                """,
            arguments: StatementArguments(ids)
        ).compactMap { row in try OutboxItem(row: row).runEventPayload().flatMap { RunInstant.parse($0.event.at) } }
        return run.ats + failed
    }

    private static func topicRef(_ db: Database, _ topicId: String) throws -> TopicRef? {
        guard
            let row = try Row.fetchOne(db, sql: "SELECT id, slug, name FROM topic WHERE id = ?", arguments: [topicId]),
            let id = UUID(uuidString: row["id"])
        else { return nil }
        return TopicRef(id: id, slug: row["slug"], name: row["name"])
    }

    /// The fields a tap needs from the run's state (§3.2), or nil when the state has no target for
    /// it.
    struct Fields: Equatable {
        var seg: Int?
        var step: String?
        var pauseId: String?
        /// A reopen's or remove's (timers2.md §3.4).
        var target: String?
    }

    /// `target`: a remove's event (`RunTapTarget.event`); ignored by the other taps. A run
    /// "resuming" from its entry (timers2.md §5.3) takes only a discard (its revert) until the ack.
    static func target(_ run: LocalRun, _ type: RunTapType, _ target: RunTapTarget = .current) -> Fields? {
        let open = run.state.open
        if run.resuming, type != .discard { return nil }
        switch type {
        case .next, .lap:
            return open.map { Fields(seg: $0.index) }
        case .skip:
            guard let open, let step = open.kind == .step ? open.step : run.state.nextStep else { return nil }
            return Fields(seg: open.index, step: step)
        case .pause:
            return open == nil || run.state.pausedSince != nil ? nil : Fields()
        case .resume:
            return run.openPauseId.map { Fields(pauseId: $0) }
        case .stop:
            return run.isOpen ? Fields() : nil
        case .discard:
            return run.isOpen || run.status == .finishing ? Fields() : nil
        case .finish:
            return run.status == .finishing || run.status == .stopped ? Fields() : nil
        case .reopen:
            // The stop that closed it (the ordering rule keys on it, §5.5).
            return run.status == .stopped || run.status == .finishing ? Fields(target: run.state.terminalId) : nil
        case .remove:
            guard case .event(let event) = target else { return nil }
            let id = event.lowercased()
            let removable: Set<RunEventType> = [.pause, .lap, .mark]  // a mark: run-epic.md §1.3
            let named = run.events.contains { $0.id.lowercased() == id && removable.contains($0.type) }
            let gap = run.state.pauses.contains { $0.id?.lowercased() == id }
            return named || gap ? Fields(target: id) : nil
        }
    }

    /// Whether the target moved since the user saw `expect`.
    static func moved(_ run: LocalRun, _ type: RunTapType, _ fields: Fields, _ expect: RunTapExpect) -> Bool {
        switch type {
        case .next, .lap: fields.seg != expect.seg
        case .skip: fields.seg != expect.seg || fields.step != expect.step
        case .pause: expect.paused || run.state.pausedSince != nil
        case .resume: !expect.paused || fields.pauseId != expect.pauseId?.lowercased()
        case .stop, .finish, .discard, .reopen, .remove: false
        }
    }
}

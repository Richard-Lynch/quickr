import Foundation
import GRDB
import QuickrCore

/// Keeps the pending run alerts equal to what `RunAlertPlan` wants (timers2.md §9.1).
///
/// Each `reconcile` compares the desired requests with the pending `quickr.alert.*` ones on
/// identifier, `fireAt` and content: it adds the missing, removes the stale and replaces the
/// changed (a pause, a resume or a corrected alert time moves `fireAt` under the same
/// identifier). A run that stops, is discarded, pauses or leaves the local view has no desired
/// requests, so all of its `quickr.alert.{run_id}.*` are cancelled; a lap leaves the old
/// segment's and schedules the new one's.
///
/// **The fired record** (lap-move.md §3.6, `Ledger`): an alert is remembered by its identifier,
/// `(run, opener event id, alert key)`, never by `seg_started_at`, so a move or a backdated
/// pause that puts its instant back in the future can't fire it again. Each pass first records
/// what has fired: every request it added whose `fireAt` has passed (the system delivered it;
/// delivered notifications are not read back, as they aren't reliable after a clear), and every
/// alert of an open, running segment whose instant is at or before now (`RunAlertPlan.passed`:
/// after a move earlier, those are never scheduled). The planner then leaves the recorded ones
/// out. The record is kept by `LedgerStore` across launches (the app's: `UserDefaults`), capped
/// at `Ledger.capacity` identifiers. It retires Phase A's `alert_floor`.
///
/// The app reconciles on every change to the local view (`LocalStore.observeRunAlerts`: this
/// device's taps and sync applying a page) and when it becomes active. A Live Activity push runs
/// no app code, so it is not a trigger (OQ-11). Calls are serialised; one that arrives while
/// another runs is coalesced into the next pass, which plans from the latest input.
public actor RunAlertScheduler {
    /// What the planner reads for each open run.
    public struct Subject: Sendable, Hashable {
        public var run: LocalRun
        /// The pinned version's timer; nil when that version isn't stored (no alerts then).
        public var timer: TopicTimer?
        public var topicName: String

        public init(run: LocalRun, timer: TopicTimer?, topicName: String) {
            self.run = run
            self.timer = timer
            self.topicName = topicName
        }
    }

    /// One store's view, read in one transaction (`read`).
    public struct Input: Sendable, Hashable {
        public var serverId: String
        public var serverOffsetMs: Int
        public var subjects: [Subject]

        public init(serverId: String, serverOffsetMs: Int = 0, subjects: [Subject]) {
            self.serverId = serverId
            self.serverOffsetMs = serverOffsetMs
            self.subjects = subjects
        }

        /// The open local runs with their pinned timers and topic names, and the server offset.
        public static func read(_ db: Database, serverId: String) throws -> Input {
            let offset = try Int.fetchOne(db, sql: "SELECT server_offset_ms FROM sync_state WHERE id = 1") ?? 0
            var timers: [String: TopicTimer?] = [:]
            let subjects = try RunOverlay.localRuns(db).filter(\.isOpen).map { run -> Subject in
                let topicId = run.topicId.wireString
                let key = "\(topicId)#\(run.version)"
                if timers[key] == nil {
                    let json = try String.fetchOne(
                        db, sql: "SELECT timer_json FROM topic_version WHERE topic_id = ? AND version = ?",
                        arguments: [topicId, run.version])
                    timers[key] = try json.map { try StoreJSON.decode(TopicTimer.self, $0) }
                }
                let name = try String.fetchOne(db, sql: "SELECT name FROM topic WHERE id = ?", arguments: [topicId])
                return Subject(run: run, timer: timers[key] ?? nil, topicName: name ?? run.topic?.name ?? "")
            }
            return Input(serverId: serverId, serverOffsetMs: offset, subjects: subjects)
        }
    }

    /// Device-clock `fireAt`s this close are the same request when the server-clock instant
    /// (`server_fire_at_ms`, compared exactly with the rest of the content) is unchanged: the
    /// server offset is re-estimated on every response (`StoreServerOffset`) by a few ms. Any
    /// change to the run or the alert time moves the server instant and replaces the request.
    public static let fireAtTolerance: TimeInterval = 1

    /// The fired record (lap-move.md §3.6) and the requests this scheduler added, by identifier.
    public struct Ledger: Codable, Sendable, Hashable {
        /// At most this many fired identifiers are kept (the oldest go first): far more than the
        /// alerts of the runs any device has open at once.
        public static let capacity = 512

        /// Fired identifiers, oldest first.
        public var fired: [String] = []
        /// The requests added and not removed since, with their device-clock `fireAt`.
        public var scheduled: [String: Date] = [:]

        public init(fired: [String] = [], scheduled: [String: Date] = [:]) {
            self.fired = fired
            self.scheduled = scheduled
        }

        /// Records `ids` as fired (once each), dropping the oldest past `capacity`.
        mutating func record(_ ids: some Sequence<String>) {
            var known = Set(fired)
            for id in ids where known.insert(id).inserted { fired.append(id) }
            if fired.count > Self.capacity { fired.removeFirst(fired.count - Self.capacity) }
        }
    }

    /// Where the ledger is kept between launches.
    public struct LedgerStore: Sendable {
        public var load: @Sendable () -> Ledger?
        public var save: @Sendable (Ledger) -> Void

        public init(load: @escaping @Sendable () -> Ledger?, save: @escaping @Sendable (Ledger) -> Void) {
            self.load = load
            self.save = save
        }

        /// Kept in memory only (tests, and a process that never schedules).
        public static let memory = LedgerStore(load: { nil }, save: { _ in })

        /// `defaults[key]`, JSON.
        public static func userDefaults(_ defaults: UserDefaults, key: String = "quickr.runAlerts.ledger")
            -> LedgerStore
        {
            nonisolated(unsafe) let defaults = defaults
            return LedgerStore(
                load: { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Ledger.self, from: $0) } },
                save: { ledger in defaults.set(try? JSONEncoder().encode(ledger), forKey: key) })
        }
    }

    private let center: any NotificationCenterProtocol
    private let now: @Sendable () -> Date
    private let ledgerStore: LedgerStore
    /// The fired record and what was added (loaded at the first pass).
    private var ledger: Ledger?
    private var next: Input?
    private var running = false
    /// Callers coalesced into the running pass.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(
        center: any NotificationCenterProtocol, now: @escaping @Sendable () -> Date = { Date() },
        ledger: LedgerStore = .memory
    ) {
        self.center = center
        self.now = now
        ledgerStore = ledger
    }

    /// The fired record now (lap-move.md §3.6).
    public var fired: [String] { ledger?.fired ?? ledgerStore.load()?.fired ?? [] }

    /// The desired requests for `input`, now, leaving out the fired ones.
    public func desired(_ input: Input) -> [LocalNotificationRequest] {
        let now = now()
        let fired = Set(ledger?.fired ?? [])
        return input.subjects.flatMap { subject -> [LocalNotificationRequest] in
            guard let timer = subject.timer else { return [] }
            return RunAlertPlan.requests(
                run: subject.run, timer: timer, now: now, serverOffsetMs: input.serverOffsetMs,
                topicName: subject.topicName, serverId: input.serverId, fired: fired)
        }
    }

    /// Records what has fired by now (lap-move.md §3.6): the requests added here whose `fireAt`
    /// has passed, and the passed alerts of `input`'s running segments.
    private func recordFired(_ input: Input) {
        let now = now()
        var ledger = ledger ?? ledgerStore.load() ?? Ledger()
        let before = ledger
        let delivered = ledger.scheduled.filter { $0.value <= now }.keys.sorted()
        for id in delivered { ledger.scheduled[id] = nil }
        ledger.record(delivered)
        for subject in input.subjects {
            guard let timer = subject.timer else { continue }
            ledger.record(
                RunAlertPlan.passed(run: subject.run, timer: timer, now: now, serverOffsetMs: input.serverOffsetMs))
        }
        self.ledger = ledger
        if ledger != before { ledgerStore.save(ledger) }
    }

    /// Brings the pending run alerts in line with `input`. Returns once the pass that covers it
    /// has finished (another caller's, when this one was coalesced into it).
    public func reconcile(_ input: Input) async {
        next = input
        guard !running else {
            await withCheckedContinuation { waiters.append($0) }
            return
        }
        running = true
        while let input = next {
            next = nil
            recordFired(input)
            await apply(desired(input))
        }
        running = false
        let done = waiters
        waiters = []
        for waiter in done { waiter.resume() }
    }

    /// Cancels every pending run alert (no bound store, or signed out of its server).
    public func cancelAll() async {
        await reconcile(Input(serverId: "", subjects: []))
    }

    private func apply(_ desired: [LocalNotificationRequest]) async {
        // Outside any transaction (notifications.md N6).
        let pending = await center.pendingNotificationRequests().filter { $0.id.hasPrefix(RunAlerts.identifierPrefix) }
        var ledger = self.ledger ?? Ledger()
        let before = ledger
        // Pending ones added by an earlier process count as added here: they fire unless removed.
        for snapshot in pending where ledger.scheduled[snapshot.id] == nil {
            if let date = snapshot.date { ledger.scheduled[snapshot.id] = date }
        }
        defer {
            self.ledger = ledger
            if ledger != before { ledgerStore.save(ledger) }
        }
        /// Codex r2: whether the request added as `id` has fired since `recordFired` (its time
        /// passed while this pass awaited the centre): recorded then, and not added again.
        func firedDuringThePass(_ id: String) -> Bool {
            guard let fireAt = ledger.scheduled[id], fireAt <= now() else { return false }
            ledger.scheduled[id] = nil
            ledger.record([id])
            return true
        }
        let wanted = Dictionary(desired.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stale = pending.filter { wanted[$0.id] == nil }.map(\.id)
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        for id in stale where !firedDuringThePass(id) { ledger.scheduled[id] = nil }
        let current = Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for request in desired where !(current[request.id].map { Self.matches($0, request) } ?? false) {
            // M1-REVIEW P2-2: one that came due during the pass (planned ahead of `now`) was
            // delivered meanwhile, or is past: added now, it would fire (again) about 1 s late.
            // The clock is read right before each add, as an earlier add may have suspended. Not a
            // window ahead of it: an alert planned less than a second out is still to schedule.
            // A pending one it would have replaced goes: its new time has passed.
            if firedDuringThePass(request.id) || request.fireAt.map({ $0 <= now() }) == true {
                if current[request.id] != nil {
                    center.removePendingNotificationRequests(withIdentifiers: [request.id])
                    ledger.scheduled[request.id] = nil
                }
                continue
            }
            // Same identifier: the system replaces the pending request.
            let replaced = ledger.scheduled[request.id]
            do {
                try await center.add(request)
                ledger.scheduled[request.id] = request.fireAt
            } catch {}
            // Codex r3: the request it replaced came due while the add was suspended, so it may
            // have fired: recorded, and the replacement goes (never twice; the rare cost is that
            // one that hadn't fired yet is lost).
            if let replaced, replaced <= now() {
                center.removePendingNotificationRequests(withIdentifiers: [request.id])
                ledger.scheduled[request.id] = nil
                ledger.record([request.id])
            }
        }
    }

    /// Whether the pending `snapshot` is `request`: the same content (the server-clock instant
    /// included), and the device-clock `fireAt` within the tolerance.
    static func matches(_ snapshot: NotificationSnapshot, _ request: LocalNotificationRequest) -> Bool {
        guard let fireAt = request.fireAt, let date = snapshot.date,
            abs(date.timeIntervalSince(fireAt)) < fireAtTolerance
        else { return false }
        var pendingInfo = snapshot.quickr
        var wantedInfo = request.quickr
        pendingInfo?.fireAtMs = nil
        wantedInfo?.fireAtMs = nil
        return snapshot.title == request.title && snapshot.body == request.body
            && snapshot.threadIdentifier == (request.threadIdentifier ?? "")
            && snapshot.categoryIdentifier == (request.categoryIdentifier ?? "")
            && snapshot.sound == request.sound && snapshot.interruptionLevel == request.interruptionLevel
            && pendingInfo == wantedInfo
    }
}

extension LocalStore {
    /// The run alerts' input, again on every change to what it reads: the local view of runs
    /// (this device's taps, sync applying a page), the pinned versions, the topic names and the
    /// server offset.
    public func observeRunAlerts(refresh: AsyncStream<Void>? = nil)
        -> AsyncThrowingStream<RunAlertScheduler.Input, any Error>
    {
        let serverId = serverId
        return StoreObservation.values(in: writer, refresh: refresh) { db in
            try RunAlertScheduler.Input.read(db, serverId: serverId)
        }
    }

    /// The run alerts' input, once.
    public func runAlertInput() async throws -> RunAlertScheduler.Input {
        let serverId = serverId
        return try await writer.read { db in try RunAlertScheduler.Input.read(db, serverId: serverId) }
    }
}

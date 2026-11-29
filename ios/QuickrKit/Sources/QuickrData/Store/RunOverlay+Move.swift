import Foundation
import GRDB
import QuickrCore

// Move in the local view (lap-move.md §3.5): an entry's run read from its cached getRun, the
// entry's timing re-projected by its queued moves (a local fold v5), and the windows Move offers.
// A live run (one in the view) needs none of this: its queued move is one of its events, so the
// view's fold already shows it, and `LocalRun.moveTargets()` gives its windows.

/// What Move can do on an entry (lap-move.md §3.5, §4.3).
public enum EntryMoveAvailability: Sendable, Hashable {
    /// The run's events are here and describe the entry: these boundaries and edges can move.
    case available([RunMoveTarget])
    /// No usable copy of the run's events here (never fetched, offline, or older than the entry):
    /// Move is disabled with ``connectToMove``, until `EntryActionsModel.loadRunEvents()` fetches
    /// them.
    case needsEvents
    /// Nothing can be moved: no timing, an edited one (Edit times), the run's version isn't stored
    /// here, or the run is open here (the run screen moves its boundaries).
    case unavailable

    /// The disabled Move's words without the run's events (lap-move.md §3.5).
    public static let connectToMove = "Connect to move times."

    /// The movable boundaries and edges; none unless `.available`.
    public var targets: [RunMoveTarget] {
        if case .available(let targets) = self { return targets }
        return []
    }
}

extension Array where Element == RunMoveTarget {
    /// The target that retimes `edge`, if that boundary or edge can be moved.
    public func target(for edge: RunMoveTarget.Edge) -> RunMoveTarget? { first { $0.edge == edge } }

    /// The target a move of event `id` (lowercase or not) retimes, if it can be moved.
    public func target(id: String) -> RunMoveTarget? {
        let id = id.lowercased()
        return first { $0.target == id }
    }
}

extension RunOverlay {
    // MARK: - The cached run of an entry

    /// An entry's run, as getRun served it (lap-move.md §3.5), is kept in `stats_cache` under this
    /// key: the same epoch rule as stats (a row fetched under another epoch is never read) and the
    /// same cleanup with its topic, with no schema change. The store file belongs to one server
    /// and generation, so the key needs no scope.
    public static func runCacheKey(_ runId: String) -> String { "run|\(runId.lowercased())" }

    /// The cached getRun of `runId` under the store's epoch; nil when there is none (or it no
    /// longer decodes).
    static func cachedRun(_ db: Database, id: String) throws -> Run? {
        guard let row = try StatsLoader.read(db, key: runCacheKey(id)) else { return nil }
        return try? RunDTO.decode(Data(row.payload.utf8), using: WireCoding.decoder()).toDomain()
    }

    /// An ack's run replaces its cached copy, when there is one and the ack's is newer: the entry
    /// the ack carries then still matches it (`entryRun`), so Move stays available after a move.
    static func refreshCachedRun(_ db: Database, _ run: Run) throws {
        let key = runCacheKey(run.id.wireString)
        guard let cached = try cachedRun(db, id: run.id.wireString), cached.revision < run.revision else { return }
        let payload = String(decoding: try WireCoding.encoder().encode(RunDTO(run)), as: UTF8.self)
        try db.execute(
            sql: "UPDATE stats_cache SET payload_json = ? WHERE key = ?", arguments: [payload, key])
    }

    /// An entry's run as Move reads it: the cached getRun's events, then this device's queued
    /// events for the run (in `seq` order), over the run version's timer.
    public struct EntryRun: Sendable {
        public var run: Run
        public var timer: TopicTimer
        /// The stored entry's (unprojected) timing, which the cached events reproduce.
        public var timing: Timing
        public var topicId: String
        public var events: [RunEvent]
    }

    enum EntryRunLookup: Sendable {
        case ready(EntryRun)
        case needsEvents
        case unavailable
    }

    /// The entry `id`'s run for Move: `.unavailable` without a stored, unedited timing or the
    /// version's timer; `.needsEvents` without a cached getRun that still describes the entry (its
    /// fold, projected, has the stored timing's instants: a move or remove made elsewhere since
    /// makes it stale).
    static func entryRun(_ db: Database, id: String) throws -> EntryRunLookup {
        let id = id.lowercased()
        guard let stored = try storedEntry(db, id: id), let timing = stored.timing, !timing.edited,
            let timer = try VersionBook(db).info(stored.topicId, stored.version).timer
        else { return .unavailable }
        guard let run = try cachedRun(db, id: id), !run.edited, run.status == .stopped,
            let folded = try? RunFold.fold(runId: id, timer: timer, events: run.foldEvents),
            let projected = try? RunFold.projectTiming(folded, steps: timer.steps),
            sameInstants(projected, timing)
        else { return .needsEvents }
        let queued = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM outbox_item
                WHERE kind = 'run.event' AND state IN ('pending', 'in_flight', 'uncertain') AND entity_id = ?
                ORDER BY seq
                """,
            arguments: [id]
        ).map(OutboxItem.init(row:)).compactMap { item in
            (try? item.runEventPayload()).flatMap { queuedEvent(item, $0) }
        }
        return .ready(
            EntryRun(run: run, timer: timer, timing: timing, topicId: stored.topicId, events: run.foldEvents + queued))
    }

    /// Whether two timings have the same boundaries and pauses (what Move's windows read).
    static func sameInstants(_ a: Timing, _ b: Timing) -> Bool {
        a.startedAt == b.startedAt && a.endedAt == b.endedAt
            && a.segments.map { [$0.startedAt, $0.endedAt] } == b.segments.map { [$0.startedAt, $0.endedAt] }
            && a.pauses.map { [$0.start, $0.end] } == b.pauses.map { [$0.start, $0.end] }
    }

    /// What Move can do on entry `id` now (lap-move.md §3.5): the windows of a local fold v5 of
    /// the cached events and the queued ones. `.unavailable` while the run is in the local view.
    public static func entryMoveAvailability(_ db: Database, entryId id: String) throws -> EntryMoveAvailability {
        if try localRun(db, id: id) != nil { return .unavailable }
        switch try entryRun(db, id: id) {
        case .unavailable: return .unavailable
        case .needsEvents: return .needsEvents
        case .ready(let run):
            let targets = try RunFold.moveTargets(runId: id, timer: run.timer, events: run.events)
            return .available(targets)
        }
    }

    /// The timing a local fold v5 of entry `id`'s cached and queued events projects (the entry
    /// with its queued moves, and removes, applied), or nil when Move can't read the run.
    static func movedTiming(_ db: Database, id: String) throws -> Timing? {
        guard case .ready(let run) = try entryRun(db, id: id),
            let state = try? RunFold.fold(runId: id, timer: run.timer, events: run.events),
            var timing = try? RunFold.projectTiming(state, steps: run.timer.steps)
        else { return nil }
        timing.terminalId = timing.terminalId ?? run.timing.terminalId
        return timing
    }
}

extension LocalStore {
    /// What Move can do on entry `entryId` now (`RunOverlay.entryMoveAvailability`).
    public func entryMoveAvailability(entryId: String) async throws -> EntryMoveAvailability {
        try await writer.read { db in try RunOverlay.entryMoveAvailability(db, entryId: entryId) }
    }
}

extension LocalRun {
    /// The boundaries and pause edges a move can retime now, with their windows (lap-move.md
    /// §3.3, §3.5): the view's fold v5 (its queued moves included). None while the pinned
    /// version isn't stored here, while "resuming" from its entry, or once discarded. A target's
    /// `range(now:)` with `now` = `backdateNow(serverNow:)` is the sheet's range.
    public func moveTargets() -> [RunMoveTarget] {
        guard !resuming, let timer, status != .discarded,
            let targets = try? RunFold.moveTargets(runId: id, timer: timer, events: events)
        else { return [] }
        return targets
    }
}

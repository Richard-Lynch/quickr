import Foundation
import GRDB
import QuickrCore

// Reopen and remove in the local view (timers2.md §5.3, A14, A15): the "resuming" projection of
// a reopen queued from an entry, the entries hidden while their run is open, an entry's timing
// re-projected by its queued removes, and the store's half of `resumable`. The PWA's
// `lib/runs/localView.ts` (`reopenState`, `resumingRun`, `hiddenEntryIds`, `projectedEntryTiming`).

/// This device's run events still in the outbox for one run (`RunOverlay.queuedRunChanges`), as
/// Edit times needs them: a timing save would freeze the run and void every one (`run_edited`).
public struct QueuedRunChanges: Sendable, Hashable {
    /// The types of the queued events.
    public var types: Set<RunEventType>
    /// One of them needs a higher API level than the server reports, so it stays queued until the
    /// server's update (run-epic.md §1.9).
    public var waitingForServer: Bool

    public init(types: Set<RunEventType> = [], waitingForServer: Bool = false) {
        self.types = types
        self.waitingForServer = waitingForServer
    }

    /// What Edit times says while it waits, naming what it waits for; nil when nothing is queued.
    public var editTimesMessage: String? {
        if types.isEmpty { return nil }
        if waitingForServer { return ServerLevelGate.waitingText }
        switch types {
        case [.remove]: return "Edit times once the removal has synced."
        case [.move]: return "Edit times once the move has synced."
        case [.exclude]: return "Edit times once the flag has synced."
        default: return "Edit times once this run's queued changes have synced."
        }
    }
}

extension RunOverlay {
    // MARK: - Reopened and reverted runs

    /// Whether a reopen in the run's events applied, or was reverted since.
    static func isReopened(_ state: RunState, _ events: [RunEvent]) -> Bool {
        events.contains { event in
            event.type == .reopen
                && [.applied, .void(.reverted)].contains(state.effects[event.id.lowercased()] ?? .void(.stale))
        }
    }

    /// Whether a discard reverted one of the run's reopens (timers2.md §3.4).
    static func isReverted(_ state: RunState, _ events: [RunEvent]) -> Bool {
        events.contains { $0.type == .reopen && state.effects[$0.id.lowercased()] == .void(.reverted) }
    }

    /// Whether a reopened run has its entry (timers2.md §4.1), as far as this device can tell: the
    /// entry is here; or a finish made it (the server's, or this device's, which is sent only once
    /// the run is stopped or finishing); or the stop the reopen named is this device's and carried
    /// answers; or the version has no required question (so any stop made one). Not knowing the
    /// version counts as yes (the server decides; nothing is projected for it either way).
    static func hasEntry(
        _ db: Database, id: String, server: Run?, events: [RunEvent], mine: [(OutboxItem, RunEventPayload)],
        requiresAnswers: Bool?
    ) throws -> Bool {
        if try !ServerLayer.isTombstoned(db, kind: .entry, id: id),
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM entry WHERE id = ?)", arguments: [id]) == true
        {
            return true
        }
        if server?.events.contains(where: { $0.event.type == .finish && $0.effect == .applied }) == true { return true }
        if mine.contains(where: { $0.1.type == .finish }) { return true }
        let target = events.first { $0.type == .reopen && $0.target != nil }?.target
        if let target, let stop = mine.first(where: { $0.0.id.lowercased() == target }), stop.1.event.answers != nil {
            return true
        }
        return requiresAnswers != true
    }

    /// `state` (closed: stopped or finishing) reopened by the first of `taps` that reopens it, and
    /// the taps after that one; `state` and `taps` unchanged when none does. For the overlay of a
    /// run whose version isn't stored (no step list): taps queued before the reopen are left to
    /// the server.
    static func reopened(_ state: RunState, taps: [RunEvent]) -> (RunState, [RunEvent]) {
        guard state.status == .stopped || state.status == .finishing,
            let at = taps.firstIndex(where: { tap in
                tap.type == .reopen && state.effects[tap.id.lowercased()] == nil
                    && (tap.target == nil || tap.target?.lowercased() == state.terminalId)
            })
        else { return (state, taps) }
        return (reopenState(state, reopen: taps[at], steps: nil, laps: nil), Array(taps[(at + 1)...]))
    }

    /// `state` (stopped) reopened by `reopen` (timers2.md §3.4): the last segment open again from
    /// its start, the gap from the stop to the reopen a pause carrying the stop's id. What the fold
    /// makes of a reopen with no taps after it, built without the events: for the overlay (no
    /// step list) and for a reopen from an entry (no events at all, §5.3). The approved §5.3
    /// reading (t2-m1-lead, F1-OUTBOX): the run doesn't jump when the ack lands.
    ///
    /// Carry on (`reopen.gap == .active`, run-epic.md §1.6): no gap pause, the time since the stop
    /// is the open segment's own, unless the stop had ended a pause of the owner's, which is then
    /// open again (the timing's provenance says so: a `startId` and no `endId`, ending at the stop). Either way the reopened run has no automatic end any more
    /// (`autoEnded` false), so the flag the automatic stop gave its last segment goes with it, and
    /// `lastActivityAt` is the reopen's instant. Lap types are walked with each lap's own type as
    /// its name (`RunFold.LapWalk`), so a named lap keeps its type.
    static func reopenState(
        _ state: RunState, reopen: RunEvent, steps: [TopicTimer.Step]?, laps: [TopicTimer.LapType]?
    ) -> RunState {
        guard let last = state.segments.last, let endedAt = state.endedAt else { return state }
        var s = state
        let segments = Array(state.segments.dropLast())
        let lapCount = segments.count { $0.kind == .lap }
        let done = Set(state.segments.compactMap(\.step) + state.skipped)
        s.status = .running
        s.endedAt = nil
        s.open = RunOpenSegment(
            index: segments.count, kind: last.kind, step: last.step, label: last.label, startedAt: last.startedAt,
            lapType: last.lapType, excluded: state.autoEnded ? false : last.excluded, eventId: last.eventId,
            openedBy: last.openedBy)
        s.nextStep = steps?.first { !done.contains($0.key) }?.key
        s.pausedSince = nil
        s.segments = segments
        if reopen.gap != .active {
            s.pauses = state.pauses + [RunPause(start: endedAt, end: reopen.at, id: state.terminalId)]
        } else if let pause = state.pauses.last, pause.end == endedAt, pause.startId != nil, pause.endId == nil {
            // The stop ended a pause the owner began (no resume ended it: a pause that reached the
            // server after the automatic stop, stamped before it). With Carry on that stop is no
            // role any more, so the fold leaves the pause open: the run is paused since its start,
            // and the time away is paused, not the lap's.
            s.status = .paused
            s.pausedSince = pause.start
            s.pauses = Array(state.pauses.dropLast())
        }
        // As the fold's (run-epic.md §1.6): the reopen is the latest activity.
        s.lastActivityAt = max(s.pauses.map(\.end).reduce(last.startedAt, max), reopen.at)
        s.autoEnded = false
        s.effects[reopen.id.lowercased()] = .applied
        s.terminalId = nil
        if let laps, !laps.isEmpty {
            var walk = RunFold.LapWalk(laps)
            for segment in state.segments where segment.kind == .lap { _ = walk.take(segment.lapType) }
            s.nextLapType = walk.nextKey()
        } else {
            s.nextLapType = nil
        }
        s.lapCount = lapCount
        s.reopenId = reopen.id.lowercased()
        return s
    }

    // MARK: - Resuming (timers2.md §5.3)

    /// A run that only a reopen queued from its entry knows: no run row here, no start queued.
    /// Projected from the entry's timing as the reopen leaves it, "resuming" until the ack
    /// replaces it with the server's run. A discard queued after it reverts it: the entry's state
    /// again, stopped (its entry exists, so nothing is projected for it). Nil without a queued
    /// reopen, or when the entry isn't here.
    static func resuming(_ db: Database, id: String, queued: [OutboxItem], _ book: VersionBook) throws -> LocalRun? {
        let mine = queued.compactMap { item in (try? item.runEventPayload()).map { (item, $0) } }
        guard let at = mine.firstIndex(where: { $0.1.type == .reopen }),
            let reopen = queuedEvent(mine[at].0, mine[at].1),
            let stored = try storedEntry(db, id: id), var timing = stored.timing,
            try topicExists(db, stored.topicId)
        else { return nil }
        let info = try book.info(stored.topicId, stored.version)
        // M1-REVIEW P2-5 (R26): the removes queued before the reopen apply to the entry's timing
        // first, as the server folds them (`entryProjection` skips them once this run is shown).
        // With a move among them (lap-move.md §3.5), a fold v5 of the run's cached events and those
        // edits, when the events are here.
        if mine[..<at].contains(where: { $0.1.type == .move }), case .ready(let cached) = try entryRun(db, id: id),
            let folded = try? RunFold.fold(
                runId: id, timer: cached.timer,
                events: cached.run.foldEvents + mine[..<at].compactMap { queuedEvent($0.0, $0.1) }),
            var moved = try? RunFold.projectTiming(folded, steps: cached.timer.steps)
        {
            moved.terminalId = moved.terminalId ?? timing.terminalId
            timing = moved
        } else {
            for (_, payload) in mine[..<at] where payload.type == .remove {
                guard let target = payload.event.target?.lowercased() else { continue }
                timing = removing(target, from: timing, laps: info.timer?.laps)
            }
        }
        let closed = RunState(
            status: .stopped, startedAt: timing.startedAt, endedAt: timing.endedAt, open: nil, nextStep: nil,
            pausedSince: nil, segments: timing.segments, skipped: timing.skipped, pauses: timing.pauses, effects: [:],
            terminalId: timing.terminalId?.lowercased(), marks: timing.marks, autoEnded: timing.autoEnded)
        let discard = mine[(at + 1)...].first { $0.1.type == .discard }
        var state = reopenState(closed, reopen: reopen, steps: info.steps, laps: info.timer?.laps)
        if let discard {
            state = closed
            state.effects = [reopen.id: .void(.reverted), discard.0.id.lowercased(): .applied]
        }
        let last = timing.segments.last
        let opener = timing.segments.count == 1 ? id.lowercased() : last?.eventId?.lowercased()
        return LocalRun(
            id: id, topicId: try .wire(stored.topicId, "entry.topic_id"), topic: mine[at].1.topic,
            version: stored.version, status: state.status, state: state,
            events: mine.compactMap { queuedEvent($0.0, $0.1) }, aliases: [], server: nil, queued: queued,
            steps: info.steps, requiresAnswers: info.requiresAnswers, hasQuestions: info.hasQuestions,
            timer: info.timer, resuming: discard == nil, resumingOpenerId: discard == nil ? opener : nil)
    }

    /// The server layer's entry `id`: its topic, version and timing. Nil when absent or
    /// tombstoned.
    static func storedEntry(_ db: Database, id: String) throws -> (topicId: String, version: Int, timing: Timing?)? {
        let id = id.lowercased()
        guard try !ServerLayer.isTombstoned(db, kind: .entry, id: id),
            let row = try Row.fetchOne(
                db, sql: "SELECT topic_id, version, timing_json FROM entry WHERE id = ?", arguments: [id])
        else { return nil }
        let timing = try (row["timing_json"] as String?).map { try StoreJSON.decode(TimingDTO.self, $0).toDomain() }
        return (row["topic_id"], row["version"], timing)
    }

    // MARK: - Entries (timers2.md §5.3, A14)

    /// What the local view of runs changes about entries: the ids not to show as entries (a
    /// locally open or finishing run's: the run represents it, OQ-14; counts, due state and stats
    /// still count it), and the timings re-projected by this device's queued removes, moves and
    /// excludes of a run that isn't in the view (the entry stays, pending, its revision unchanged, until the
    /// ack's entry replaces it). A queued move projects through a local fold v5 of the run's
    /// cached events and the queued ones (lap-move.md §3.5, `movedTiming`); without them the
    /// timing shows its removes only.
    struct EntryProjection: Sendable {
        var hidden: Set<String> = []
        var timings: [String: Timing] = [:]

        var isEmpty: Bool { hidden.isEmpty && timings.isEmpty }

        /// `entry` with its re-projected timing, pending; nil when hidden.
        func apply(_ viewEntry: ViewEntry) -> ViewEntry? {
            let id = viewEntry.entry.id.wireString
            if hidden.contains(id) { return nil }
            guard let timing = timings[id] else { return viewEntry }
            var projected = viewEntry
            projected.entry.timing = timing
            if projected.syncState == .synced { projected.syncState = .pending }
            return projected
        }
    }

    /// The entry projection of one topic, or all.
    static func entryProjection(_ db: Database, topicId: String?) throws -> EntryProjection {
        let runs = try localRuns(db, topicId: topicId)
        var projection = EntryProjection()
        projection.hidden = Set(runs.filter { $0.isOpen || $0.status == .finishing }.map(\.id))
        let filter = topicId == nil ? "" : "AND topic_id = ?"
        // An item queued under an id that merged into a run is that run's (the alias row outlives
        // the run's close while the item is queued, `ServerLayer.close`).
        let aliases = try OutboxScope.aliases(db)
        let edits = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM outbox_item
                WHERE kind = 'run.event' AND state IN ('pending', 'in_flight', 'uncertain') \(filter)
                ORDER BY seq
                """,
            arguments: StatementArguments(topicId.map { [$0] } ?? [])
        ).map(OutboxItem.init(row:)).compactMap { item -> QueuedEdit? in
            guard let payload = try? item.runEventPayload(), let type = payload.type,
                [.remove, .move, .exclude].contains(type), let target = payload.event.target?.lowercased(),
                !runs.contains(where: { $0.answers(to: item.entityId) })
            else { return nil }
            let run = (aliases[item.entityId] ?? item.entityId).lowercased()
            guard !runs.contains(where: { $0.answers(to: run) }) else { return nil }
            return QueuedEdit(id: run, type: type, target: target, excluded: payload.event.excluded ?? true)
        }
        guard !edits.isEmpty else { return projection }
        // lap-move.md §3.5: a run with a queued move, whose events are here, is folded whole (its
        // removes included).
        var folded: Set<String> = []
        for id in Set(edits.filter { $0.type == .move }.map(\.id)) {
            guard let timing = try movedTiming(db, id: id) else { continue }
            projection.timings[id] = timing
            folded.insert(id)
        }
        let book = VersionBook(db)
        // In the order made: a remove, then a flag on the lap it left, as the server folds them.
        for edit in edits where edit.type != .move && !folded.contains(edit.id) {
            guard let stored = try storedEntry(db, id: edit.id),
                let timing = projection.timings[edit.id] ?? stored.timing
            else { continue }
            if edit.type == .exclude {
                projection.timings[edit.id] = excluding(edit.target, edit.excluded, runId: edit.id, from: timing)
            } else {
                let laps = try book.info(stored.topicId, stored.version).timer?.laps
                projection.timings[edit.id] = removing(edit.target, from: timing, laps: laps)
            }
        }
        return projection
    }

    /// This device's run events still in the outbox for run `runId` (the entry's id), whichever id
    /// they were queued under: its own, or an alias that merged into it (`run_alias`, whose row
    /// outlives the run's close while an item is queued under it, `ServerLayer.close`).
    static func queuedRunChanges(_ db: Database, runId: String) throws -> QueuedRunChanges {
        let id = runId.lowercased()
        let items = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM outbox_item
                WHERE \(ServerLayer.activeRunEvents)
                    AND (lower(entity_id) = ? OR entity_id IN (SELECT id FROM run_alias WHERE run_id = ?))
                ORDER BY seq
                """, arguments: [id, id]
        ).map(OutboxItem.init(row:))
        let level = try Int.fetchOne(db, sql: "SELECT server_api_level FROM sync_state WHERE id = 1")
        var changes = QueuedRunChanges()
        for item in items {
            if let type = try item.runEventPayload()?.type { changes.types.insert(type) }
            if let level, try item.needsLevel > level { changes.waitingForServer = true }
        }
        return changes
    }

    /// A queued `remove`, `move` or `exclude` of a run that isn't in the local view.
    private struct QueuedEdit {
        var id: String
        var type: RunEventType
        var target: String
        /// An exclude's flag (true when the event doesn't say, as the server reads it).
        var excluded: Bool
    }

    /// `timing` with the flag of the segment `target` opened set to `excluded` (run-epic.md §1.4):
    /// the segment whose `eventId` it is, or the first one for the run id. A target that isn't in
    /// the timing changes nothing (the server answers `no_target`).
    static func excluding(_ target: String, _ excluded: Bool, runId: String, from timing: Timing) -> Timing {
        guard
            let at = timing.segments.firstIndex(where: { $0.eventId?.lowercased() == target })
                ?? (target == runId.lowercased() && !timing.segments.isEmpty ? 0 : nil)
        else { return timing }
        var result = timing
        result.segments[at].excluded = excluded
        return result
    }

    /// `timing` with the pause or lap boundary `target` removed (timers2.md §3.4, §6.5): a removed
    /// pause's time becomes active; a removed lap boundary joins its segment to the one before,
    /// and later laps are relabelled, each keeping its own type as the one it names (run-epic.md
    /// §1.2, `RunFold.LapWalk`: a timing doesn't say which laps were named, so none is re-rotated).
    /// Without the lap types (`laps` nil), typed laps keep their labels. A target that isn't in the timing changes nothing (the server
    /// answers `no_target`).
    static func removing(_ target: String, from timing: Timing, laps: [TopicTimer.LapType]?) -> Timing {
        var result = timing
        if let pause = timing.pauses.first(where: { $0.id?.lowercased() == target }) {
            result.segments = timing.segments.map { segment in
                let covered = max(0, min(segment.endedAt, pause.end) - max(segment.startedAt, pause.start))
                guard covered > 0 else { return segment }
                var segment = segment
                segment.activeMs += covered
                segment.pausedMs -= covered
                return segment
            }
            result.activeMs += pause.end - pause.start
            result.pausedMs -= pause.end - pause.start
            result.pauses.removeAll { $0 == pause }
            return result
        }
        guard
            let at = timing.segments.indices.first(where: { index in
                index > 0 && timing.segments[index].openedBy == .lap
                    && timing.segments[index].eventId?.lowercased() == target
            })
        else { return timing }
        var merged = timing.segments[at - 1]
        let removed = timing.segments[at]
        merged.endedAt = removed.endedAt
        merged.activeMs += removed.activeMs
        merged.pausedMs += removed.pausedMs
        var joined = timing.segments
        joined.replaceSubrange((at - 1)...at, with: [merged])
        if laps == nil, joined.contains(where: { $0.kind == .lap && $0.lapType != nil }) {
            result.segments = joined
            return result
        }
        var walk = RunFold.LapWalk(laps ?? [])
        result.segments = joined.map { segment in
            guard segment.kind == .lap else { return segment }
            var segment = segment
            (segment.lapType, segment.label) = walk.take(segment.lapType)
            return segment
        }
        return result
    }

    // MARK: - resumable, the store's half

    /// Whether the entry's run is offered "Resume run" on tiles, toasts and the run screen
    /// (timers2.md glossary, OQ-1, A15): `RunPresentation.resumable` (an unedited timed entry
    /// within 15 minutes of its stop, or, after an automatic end, within seven days of its start:
    /// "Carry on", run-epic.md §1.6, D27), the entry is the topic's latest stop (no later timed entry,
    /// and no later stop of a run still here: a finishing run has no entry yet), and the topic
    /// has no locally open run (a reopen would be refused with 409 `conflict`), the entry's own
    /// run included (already reopened here).
    public static func resumable(_ db: Database, entryId: String, now: Date) throws -> Bool {
        guard let viewEntry = try StoreView.entry(db, id: entryId.lowercased()),
            let end = viewEntry.entry.timing?.endedAt, RunPresentation.resumable(viewEntry.entry, now: now)
        else { return false }
        let id = viewEntry.entry.id
        let topicId = viewEntry.entry.topicId.wireString
        let runs = try localRuns(db, topicId: topicId)
        if runs.contains(where: { $0.isOpen || ($0.answers(to: entryId) && $0.status == .finishing) }) {
            return false
        }
        func later(_ otherId: String, _ otherEnd: Int) -> Bool {
            (otherEnd, otherId) > (end, id.wireString)
        }
        if runs.contains(where: { run in
            !run.answers(to: entryId) && run.status != .discarded && run.state.endedAt.map { later(run.id, $0) } == true
        }) {
            return false
        }
        return try !StoreView.entries(db, topicId: topicId).contains { view in
            view.entry.id != id && view.entry.timing.map { later(view.entry.id.wireString, $0.endedAt) } == true
        }
    }
}

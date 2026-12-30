import Foundation

// Runs of timed topics (docs/specs/timers.md §2.2, §2.3, §4; fold v4: docs/specs/timers2.md §3). Every instant is an integer count of
// epoch milliseconds (`RunInstant`), never a `Date`, so durations are exact integer differences.

/// A run event's type (§3.2; `reopen` and `remove` name a `target`, timers2.md §3; `move` names a
/// `target` and its new instant `to`, lap-move.md §3.2).
public enum RunEventType: String, Sendable, Hashable, CaseIterable {
    case start, next, lap, skip, pause, resume, stop, finish, discard, reopen, remove, move
    /// Fold v6 (docs/specs/run-epic.md §1.3, §1.4): a time marker, and a lap's bad-data flag.
    case mark, exclude
}

/// How a `reopen` treats the time since the stop it reopens (run-epic.md §1.6): `pause` (and
/// absent) is the gap pause of timers2.md §3.4; `active` makes it active time of the lap.
public enum RunReopenGap: String, Sendable, Hashable, CaseIterable {
    case pause, active
}

/// A time marker of a run (run-epic.md §1.3). A `kind` a client doesn't know is a plain mark.
public struct RunMark: Sendable, Hashable, Identifiable {
    /// The `mark` event's id (lowercase).
    public var id: String
    public var at: Int
    public var label: String?
    public var kind: String

    public init(id: String, at: Int, label: String? = nil, kind: String = "mark") {
        self.id = id
        self.at = at
        self.label = label
        self.kind = kind
    }
}

/// Why an event had no effect (§4.2).
public enum VoidReason: String, Sendable, Hashable, CaseIterable {
    case merged
    case alreadyClosed = "already_closed"
    case runEdited = "run_edited"
    case entryDeleted = "entry_deleted"
    case beforeStart = "before_start"
    case afterStop = "after_stop"
    case tooLong = "too_long"
    case stale
    case noStep = "no_step"
    case alreadyPaused = "already_paused"
    case notPaused = "not_paused"
    /// A reopen a discard reverted (timers2.md §3.4).
    case reverted
    /// A reopen whose target isn't the current terminal.
    case notStopped = "not_stopped"
    /// A removed boundary or pause, a resume of a removed pause, a removed reopened stop.
    case deleted
    /// A reopen, remove or move whose target isn't (yet) one it can act on.
    case noTarget = "no_target"
    /// A move whose `to` is outside its target's window (lap-move.md §3.3).
    case outOfRange = "out_of_range"
}

/// The type of the event that opened a segment (timers2.md §3.3); `skip` is reserved.
public enum RunOpenedBy: String, Sendable, Hashable, CaseIterable {
    case start, next, lap, skip
}

/// A run's status. The fold says `stopped`; the server says `finishing` while required answers
/// are missing (§3.5).
public enum RunStatus: String, Sendable, Hashable, CaseIterable {
    case running, paused, finishing, stopped, discarded

    /// Running or paused: the topic's one open run (§4.5).
    public var isOpen: Bool { self == .running || self == .paused }
}

public enum RunSegmentKind: String, Sendable, Hashable {
    case step, lap
}

/// One event's effect: applied, or void with its reason.
public enum RunEffect: Sendable, Hashable {
    case applied
    case void(VoidReason)

    public init(_ reason: VoidReason?) { self = reason.map { .void($0) } ?? .applied }

    public var reason: VoidReason? {
        if case .void(let reason) = self { return reason }
        return nil
    }
}

/// One tap. `seg` is set for next, lap and skip, `step` for skip, `pauseId` for resume (§3.2),
/// `target` for reopen, remove and move (timers2.md §3, lap-move.md §3.2), `to` (epoch ms) for
/// move only: the boundary's new instant. Ids are compared lowercase.
public struct RunEvent: Sendable, Hashable {
    public var id: String
    public var type: RunEventType
    public var at: Int
    public var seg: Int?
    public var step: String?
    public var pauseId: String?
    public var target: String?
    public var to: Int?
    /// Fold v6 (run-epic.md §1.1). `lapType`: the type a `lap` opens. `label`, `kind`: a `mark`'s.
    /// `excluded`: an `exclude`'s flag. `gap`: a `reopen`'s. `auto`: a `stop` the server sent
    /// (an automatic end); never sent by a client.
    public var lapType: String?
    public var label: String?
    public var kind: String?
    public var excluded: Bool?
    public var gap: RunReopenGap?
    public var auto: Bool?

    public init(
        id: String, type: RunEventType, at: Int, seg: Int? = nil, step: String? = nil, pauseId: String? = nil,
        target: String? = nil, to: Int? = nil, lapType: String? = nil, label: String? = nil, kind: String? = nil,
        excluded: Bool? = nil, gap: RunReopenGap? = nil, auto: Bool? = nil
    ) {
        self.lapType = lapType
        self.label = label
        self.kind = kind
        self.excluded = excluded
        self.gap = gap
        self.auto = auto
        self.id = id
        self.type = type
        self.at = at
        self.seg = seg
        self.step = step
        self.pauseId = pauseId
        self.target = target
        self.to = to
    }
}

/// The server's cut-off (§4.4): events from arrival index `after` on are void with `reason` and
/// not folded.
public struct RunFrozen: Sendable, Hashable {
    public var after: Int
    public var reason: VoidReason

    public init(after: Int, reason: VoidReason) {
        self.after = after
        self.reason = reason
    }
}

public struct RunPause: Sendable, Hashable {
    public var start: Int
    public var end: Int
    /// The pause's owner at its end: the `pause` event's id, or a gap's stop id (a gap pause, or a
    /// user pause a gap took over); nil on a pre-v2 stored timing and after an edit (timers2.md
    /// §3.3). Never a move's target (lap-move.md §3.3).
    public var id: String?
    /// The edges' provenance (lap-move.md §3.2, §3.3): the user `pause` that began it (nil when a
    /// gap began it) and the user `resume` that ended it (nil when a gap resume or the stop ended
    /// it); both nil on a pre-v5 stored timing and after an edit. Only an edge with an id is
    /// movable, and that id is the move's `target`.
    public var startId: String?
    public var endId: String?

    public init(start: Int, end: Int, id: String? = nil, startId: String? = nil, endId: String? = nil) {
        self.start = start
        self.end = end
        self.id = id
        self.startId = startId
        self.endId = endId
    }
}

/// A closed segment (§2.3).
public struct RunSegment: Sendable, Hashable {
    public var kind: RunSegmentKind
    /// The step's key; nil for a lap.
    public var step: String?
    /// The step's label in the run's version, "Lap n", or the lap type's ("Rest 2").
    public var label: String
    public var startedAt: Int
    public var endedAt: Int
    public var activeMs: Int
    public var pausedMs: Int
    /// A lap's type key (timers2.md §3.2); nil for a step and an untyped lap.
    public var lapType: String?
    /// The `next` or `lap` event that opened the segment (nil for the first, which the start
    /// opened); nil on a pre-v2 stored timing and after an edit (timers2.md §3.3).
    public var eventId: String?
    public var openedBy: RunOpenedBy?
    /// Bad data (run-epic.md §1.4): left out of sums, stats and targets; the time still happened.
    public var excluded: Bool

    public init(
        kind: RunSegmentKind, step: String?, label: String, startedAt: Int, endedAt: Int, activeMs: Int, pausedMs: Int,
        lapType: String? = nil, eventId: String? = nil, openedBy: RunOpenedBy? = nil, excluded: Bool = false
    ) {
        self.excluded = excluded
        self.kind = kind
        self.step = step
        self.label = label
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeMs = activeMs
        self.pausedMs = pausedMs
        self.lapType = lapType
        self.eventId = eventId
        self.openedBy = openedBy
    }
}

public struct RunOpenSegment: Sendable, Hashable {
    public var index: Int
    public var kind: RunSegmentKind
    public var step: String?
    public var label: String
    public var startedAt: Int
    /// A lap's type key; nil for a step and an untyped lap.
    public var lapType: String?
    /// Bad data (run-epic.md §1.4).
    public var excluded: Bool
    /// Its opener, as `RunSegment.eventId` and `.openedBy` (nil `eventId`: the start opened it).
    public var eventId: String?
    public var openedBy: RunOpenedBy?

    public init(
        index: Int, kind: RunSegmentKind, step: String?, label: String, startedAt: Int, lapType: String? = nil,
        excluded: Bool = false, eventId: String? = nil, openedBy: RunOpenedBy? = nil
    ) {
        self.excluded = excluded
        self.eventId = eventId
        self.openedBy = openedBy
        self.index = index
        self.kind = kind
        self.step = step
        self.label = label
        self.startedAt = startedAt
        self.lapType = lapType
    }
}

/// The fold's output (§4.3), plus the run's start and (when stopped) end. `segments`, `skipped`
/// and `pauses` are the closed ones; an open pause is `pausedSince`.
public struct RunState: Sendable, Hashable {
    public var status: RunStatus
    public var startedAt: Int
    public var endedAt: Int?
    public var open: RunOpenSegment?
    /// The head of the pending steps while the run is open.
    public var nextStep: String?
    public var pausedSince: Int?
    public var segments: [RunSegment]
    public var skipped: [String]
    public var pauses: [RunPause]
    /// By lowercase event id; `finish` events are left out (the server decides them).
    public var effects: [String: RunEffect]
    /// The applied stop that closed the run (lowercase id): nil while open, after a reopen, and
    /// for a discarded run (timers2.md §3.3). A reopen names it.
    public var terminalId: String?
    /// The type of the lap a `lap` tap would open now; nil when untyped or the run isn't open.
    public var nextLapType: String?
    /// Closed lap segments.
    public var lapCount: Int
    /// The applied reopen (lowercase id) that cleared the current terminal, while the run is
    /// open: a discard now reverts it (timers2.md §3.4's `open_reopen`). Not a wire field: the
    /// fold sets it, and the DTO mapping derives it from the run's events (`RunFold.openReopen`).
    public var reopenId: String?
    /// The applied marks, by instant then id (run-epic.md §1.3).
    public var marks: [RunMark]
    /// The latest instant something happened in an open run (run-epic.md §1.6): the open
    /// segment's start, the last resume, the last applied reopen. Nil when the run isn't open or
    /// the state came from a server that doesn't send it.
    public var lastActivityAt: Int?
    /// The terminal is an automatic stop (run-epic.md §1.6): what `Timing.autoEnded` projects. Not
    /// a wire field of the state: the fold sets it, and the DTO mapping derives it from the run's
    /// events (`RunFold.autoEnded`).
    public var autoEnded: Bool

    public init(
        status: RunStatus, startedAt: Int, endedAt: Int?, open: RunOpenSegment?, nextStep: String?,
        pausedSince: Int?, segments: [RunSegment], skipped: [String], pauses: [RunPause],
        effects: [String: RunEffect], terminalId: String? = nil, nextLapType: String? = nil, lapCount: Int? = nil,
        reopenId: String? = nil, marks: [RunMark] = [], lastActivityAt: Int? = nil, autoEnded: Bool = false
    ) {
        self.autoEnded = autoEnded
        self.marks = marks
        self.lastActivityAt = lastActivityAt
        self.terminalId = terminalId
        self.nextLapType = nextLapType
        self.lapCount = lapCount ?? segments.count { $0.kind == .lap }
        self.reopenId = reopenId
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.open = open
        self.nextStep = nextStep
        self.pausedSince = pausedSince
        self.segments = segments
        self.skipped = skipped
        self.pauses = pauses
        self.effects = effects
    }
}

/// `entries.timing` (§2.3): a finished run's times.
public struct Timing: Sendable, Hashable {
    public var startedAt: Int
    /// Equals the entry's `captured_at` (T1).
    public var endedAt: Int
    public var activeMs: Int
    public var pausedMs: Int
    /// No steps, or every step has a segment and none was skipped (§9.1).
    public var complete: Bool
    public var edited: Bool
    public var segments: [RunSegment]
    public var skipped: [String]
    public var pauses: [RunPause]
    /// The applied stop's id; nil on a pre-v2 stored timing (an edit keeps it, timers2.md §3.3).
    public var terminalId: String?
    /// The marks inside the run (run-epic.md §1.3).
    public var marks: [RunMark]
    /// The terminal stop is an automatic one (run-epic.md §1.6).
    public var autoEnded: Bool

    public init(
        startedAt: Int, endedAt: Int, activeMs: Int, pausedMs: Int, complete: Bool, edited: Bool,
        segments: [RunSegment], skipped: [String], pauses: [RunPause], terminalId: String? = nil,
        marks: [RunMark] = [], autoEnded: Bool = false
    ) {
        self.marks = marks
        self.autoEnded = autoEnded
        self.terminalId = terminalId
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.activeMs = activeMs
        self.pausedMs = pausedMs
        self.complete = complete
        self.edited = edited
        self.segments = segments
        self.skipped = skipped
        self.pauses = pauses
    }
}

/// A run as the server holds it (`RunOut`): getRun, listRuns, and the `run` of a recorded event.
public struct Run: Sendable, Hashable, Identifiable {
    /// A stored event, in arrival order, with the effect the server recorded.
    public struct StoredEvent: Sendable, Hashable {
        public var event: RunEvent
        public var arrival: Int
        public var effect: RunEffect
        public var source: String

        public init(event: RunEvent, arrival: Int, effect: RunEffect, source: String) {
            self.event = event
            self.arrival = arrival
            self.effect = effect
            self.source = source
        }
    }

    public var id: UUID
    public var topicId: UUID
    /// The topic version whose steps the run follows.
    public var version: Int
    public var status: RunStatus
    public var revision: Int
    public var startedAt: Int
    public var endedAt: Int?
    public var edited: Bool
    public var events: [StoredEvent]
    public var state: RunState
    /// Ids merged into this run (§4.5).
    public var aliases: [UUID]

    public init(
        id: UUID, topicId: UUID, version: Int, status: RunStatus, revision: Int, startedAt: Int, endedAt: Int?,
        edited: Bool, events: [StoredEvent], state: RunState, aliases: [UUID]
    ) {
        self.id = id
        self.topicId = topicId
        self.version = version
        self.status = status
        self.revision = revision
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.edited = edited
        self.events = events
        self.state = state
        self.aliases = aliases
    }

    /// The events in arrival order, as the fold takes them (§4.1), whatever order they're held in.
    public var foldEvents: [RunEvent] { events.sorted { $0.arrival < $1.arrival }.map(\.event) }
}

/// The response of recordRunEvent: the event's effect, the run, and the entry once it is stopped.
public struct RunEventResult: Sendable, Hashable {
    public var eventId: String
    public var effect: RunEffect
    public var run: Run
    public var entry: Entry?

    public init(eventId: String, effect: RunEffect, run: Run, entry: Entry?) {
        self.eventId = eventId
        self.effect = effect
        self.run = run
        self.entry = entry
    }
}

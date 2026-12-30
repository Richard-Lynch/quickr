import Foundation
import QuickrCore

// Runs of timed topics (docs/specs/timers.md §3, timers2.md §3.3 and §7.1), mapped to
// QuickrCore's run models. Instants are parsed to integer epoch milliseconds (`RunInstant`) and
// never go through `Date` (timers.md §2.3); an instant, type, status or effect outside the
// contract fails the mapping.
//
// A stored timing's v2 fields (`terminal_id`, a segment's `lap_type`, `event_id` and
// `opened_by`, a pause's `id`) are plain optionals: absent on a pre-v2 stored timing (timers2.md
// §3.3). A `RunState`'s own v2 fields are required keys, and so are `RunEventOut.target` (§7.1)
// and `RunEventOut.to` (lap-move.md §3.2); all read as absent from a run cached before they
// existed. A pause's v5 provenance (`start_id`, `end_id`) is a plain optional, like its `id`:
// absent on a pre-v5 stored timing (lap-move.md §3.5).
//
// Fold v6's keys (docs/specs/run-epic.md §1.1: an event's `lap_type`, `label`, `kind`, `excluded`,
// `gap` and `auto`; a segment's `excluded`; the open segment's `excluded`, `event_id` and
// `opened_by`; a state's `marks` and `last_activity_at`; a timing's `marks` and `auto_ended`) are
// read as absent (false, none, null) when missing: from a run or timing this app stored before
// they existed, and from a server still at API level 3, which the app must keep reading until
// that server is updated (run-epic.md §1.9; `KeyedDecodingContainer.added`).

extension KeyedDecodingContainer {
    /// A key added at API level 4: `fallback` when it is missing, whether from the app's own
    /// stored JSON or from an older server's response.
    func added<T: Decodable>(_ key: Key, _ decoder: any Decoder, default fallback: T) throws -> T {
        contains(key) ? try decode(T.self, forKey: key) : fallback
    }

    func added<T>(_ key: Key, _ decoder: any Decoder) throws -> RequiredKey<T> {
        try added(key, decoder, default: RequiredKey<T>(wrappedValue: nil))
    }
}

/// `TimingMark`: an applied mark of a run (run-epic.md §1.3).
public struct TimingMarkDTO: Codable, Sendable, Hashable {
    public var id: String
    public var at: String
    @RequiredKey public var label: String?
    public var kind: String

    public init(id: String, at: String, label: String?, kind: String) {
        self.id = id
        self.at = at
        self.label = label
        self.kind = kind
    }

    public init(_ mark: RunMark) {
        self.init(id: mark.id, at: RunInstant.format(mark.at), label: mark.label, kind: mark.kind)
    }

    public func toDomain() throws -> RunMark {
        RunMark(id: id.lowercased(), at: try RunWire.instant(at, "mark.at"), label: label, kind: kind)
    }
}

/// One segment of a finished run (`TimingSegment`).
public struct TimingSegmentDTO: Codable, Sendable, Hashable {
    public var kind: String
    @RequiredKey public var step: String?
    public var label: String
    public var startedAt: String
    public var endedAt: String
    public var activeMs: Int
    public var pausedMs: Int
    public var lapType: String?
    public var eventId: String?
    public var openedBy: String?
    /// Bad data (run-epic.md §1.4).
    public var excluded: Bool = false

    enum CodingKeys: String, CodingKey {
        case kind, step, label, excluded
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case activeMs = "active_ms"
        case pausedMs = "paused_ms"
        case lapType = "lap_type"
        case eventId = "event_id"
        case openedBy = "opened_by"
    }
}

extension TimingSegmentDTO {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        _step = try c.decode(RequiredKey<String>.self, forKey: .step)
        label = try c.decode(String.self, forKey: .label)
        startedAt = try c.decode(String.self, forKey: .startedAt)
        endedAt = try c.decode(String.self, forKey: .endedAt)
        activeMs = try c.decode(Int.self, forKey: .activeMs)
        pausedMs = try c.decode(Int.self, forKey: .pausedMs)
        lapType = try c.decodeIfPresent(String.self, forKey: .lapType)
        eventId = try c.decodeIfPresent(String.self, forKey: .eventId)
        openedBy = try c.decodeIfPresent(String.self, forKey: .openedBy)
        excluded = try c.added(.excluded, decoder, default: false)
    }
}

/// `TimingPause`. `start_id` and `end_id` (lap-move.md §3.2) are required on the wire but read
/// as plain optionals (§3.5): a timing stored before fold v5 has neither.
public struct TimingPauseDTO: Codable, Sendable, Hashable {
    public var start: String
    public var end: String
    public var id: String?
    public var startId: String?
    public var endId: String?

    enum CodingKeys: String, CodingKey {
        case start, end, id
        case startId = "start_id"
        case endId = "end_id"
    }

    public init(start: String, end: String, id: String? = nil, startId: String? = nil, endId: String? = nil) {
        self.start = start
        self.end = end
        self.id = id
        self.startId = startId
        self.endId = endId
    }
}

/// `Timing`: `EntryOut.timing`, a finished run's times (timers.md §2.3).
public struct TimingDTO: Codable, Sendable, Hashable {
    public var startedAt: String
    public var endedAt: String
    public var activeMs: Int
    public var pausedMs: Int
    public var complete: Bool
    public var edited: Bool
    public var segments: [TimingSegmentDTO]
    public var skipped: [String]
    public var pauses: [TimingPauseDTO]
    public var terminalId: String?
    public var marks: [TimingMarkDTO] = []
    /// The terminal stop is an automatic one (run-epic.md §1.6).
    public var autoEnded: Bool = false

    enum CodingKeys: String, CodingKey {
        case complete, edited, segments, skipped, pauses, marks
        case terminalId = "terminal_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case activeMs = "active_ms"
        case pausedMs = "paused_ms"
        case autoEnded = "auto_ended"
    }
}

extension TimingDTO {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = try c.decode(String.self, forKey: .startedAt)
        endedAt = try c.decode(String.self, forKey: .endedAt)
        activeMs = try c.decode(Int.self, forKey: .activeMs)
        pausedMs = try c.decode(Int.self, forKey: .pausedMs)
        complete = try c.decode(Bool.self, forKey: .complete)
        edited = try c.decode(Bool.self, forKey: .edited)
        segments = try c.decode([TimingSegmentDTO].self, forKey: .segments)
        skipped = try c.decode([String].self, forKey: .skipped)
        pauses = try c.decode([TimingPauseDTO].self, forKey: .pauses)
        terminalId = try c.decodeIfPresent(String.self, forKey: .terminalId)
        marks = try c.added(.marks, decoder, default: [])
        autoEnded = try c.added(.autoEnded, decoder, default: false)
    }
}

/// `RunEventEffect`, and the `event` of a `RunEventResult` (with its id).
public struct RunEventEffectDTO: Codable, Sendable, Hashable {
    public var effect: String
    @RequiredKey public var reason: String?
}

/// `RunEventOut`: one event of a `RunOut`, in arrival order.
public struct RunEventDTO: Codable, Sendable, Hashable {
    public var id: String
    public var type: String
    public var at: String
    @RequiredKey public var seg: Int?
    @RequiredKey public var step: String?
    @RequiredKey public var pauseId: String?
    public var arrival: Int
    public var effect: String
    @RequiredKey public var reason: String?
    public var source: String
    /// The resolved target of a reopen, remove or move (a reopen sent without one: the stop the
    /// server resolved it to); null for other types.
    @RequiredKey public var target: String?
    /// A move's new instant for its target (lap-move.md §3.2); null for every other type.
    @RequiredKey public var to: String?
    /// Fold v6 (run-epic.md §1.1): a lap's named type; a mark's label and kind; an exclude's flag;
    /// a reopen's gap; a stop the server made. Null for the types that don't take them.
    @RequiredKey public var lapType: String? = nil
    @RequiredKey public var label: String? = nil
    @RequiredKey public var kind: String? = nil
    @RequiredKey public var excluded: Bool? = nil
    @RequiredKey public var gap: String? = nil
    @RequiredKey public var auto: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id, type, at, seg, step, arrival, effect, reason, source, target, to, label, kind, excluded, gap, auto
        case pauseId = "pause_id"
        case lapType = "lap_type"
    }
}

extension RunEventDTO {
    /// `target` and `to` are required on the wire, like every key of `RunEventOut`; a run cached
    /// before the server served them lacks them.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = try c.decode(String.self, forKey: .type)
        at = try c.decode(String.self, forKey: .at)
        _seg = try c.decode(RequiredKey<Int>.self, forKey: .seg)
        _step = try c.decode(RequiredKey<String>.self, forKey: .step)
        _pauseId = try c.decode(RequiredKey<String>.self, forKey: .pauseId)
        arrival = try c.decode(Int.self, forKey: .arrival)
        effect = try c.decode(String.self, forKey: .effect)
        _reason = try c.decode(RequiredKey<String>.self, forKey: .reason)
        source = try c.decode(String.self, forKey: .source)
        _target =
            decoder.isStoredJSON && !c.contains(.target)
            ? RequiredKey(wrappedValue: nil) : try c.decode(RequiredKey<String>.self, forKey: .target)
        _to =
            decoder.isStoredJSON && !c.contains(.to)
            ? RequiredKey(wrappedValue: nil) : try c.decode(RequiredKey<String>.self, forKey: .to)
        _lapType = try c.added(.lapType, decoder)
        _label = try c.added(.label, decoder)
        _kind = try c.added(.kind, decoder)
        _excluded = try c.added(.excluded, decoder)
        _gap = try c.added(.gap, decoder)
        _auto = try c.added(.auto, decoder)
    }
}

extension CodingUserInfoKey {
    /// Set by the store's JSON decoder (`StoreJSON.decode`): the JSON was written by this app,
    /// possibly by a build from before a field existed.
    static let storedJSON = CodingUserInfoKey(rawValue: "quickr.storedJSON")!
}

extension Decoder {
    var isStoredJSON: Bool { userInfo[.storedJSON] as? Bool == true }
}

/// `RunOpenSegment`.
public struct RunOpenSegmentDTO: Codable, Sendable, Hashable {
    public var index: Int
    public var kind: String
    @RequiredKey public var step: String?
    public var label: String
    public var startedAt: String
    @RequiredKey public var lapType: String?
    /// Fold v6 (run-epic.md §1.1): its bad-data flag and its opener, as a segment's.
    public var excluded: Bool
    @RequiredKey public var eventId: String?
    @RequiredKey public var openedBy: String?

    enum CodingKeys: String, CodingKey {
        case index, kind, step, label, excluded
        case startedAt = "started_at"
        case lapType = "lap_type"
        case eventId = "event_id"
        case openedBy = "opened_by"
    }

    public init(
        index: Int, kind: String, step: String?, label: String, startedAt: String, lapType: String?,
        excluded: Bool = false, eventId: String? = nil, openedBy: String? = nil
    ) {
        self.index = index
        self.kind = kind
        self.step = step
        self.label = label
        self.startedAt = startedAt
        self.lapType = lapType
        self.excluded = excluded
        self.eventId = eventId
        self.openedBy = openedBy
    }

    /// `lap_type` is required on the wire; a run cached before fold v4 lacks it (untyped).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        kind = try c.decode(String.self, forKey: .kind)
        _step = try c.decode(RequiredKey<String>.self, forKey: .step)
        label = try c.decode(String.self, forKey: .label)
        startedAt = try c.decode(String.self, forKey: .startedAt)
        _lapType =
            decoder.isStoredJSON && !c.contains(.lapType)
            ? RequiredKey(wrappedValue: nil) : try c.decode(RequiredKey<String>.self, forKey: .lapType)
        excluded = try c.added(.excluded, decoder, default: false)
        _eventId = try c.added(.eventId, decoder)
        _openedBy = try c.added(.openedBy, decoder)
    }
}

/// `RunState`: the fold's output (timers.md §4.3).
public struct RunStateDTO: Codable, Sendable, Hashable {
    public var status: String
    public var startedAt: String
    @RequiredKey public var endedAt: String?
    @RequiredKey public var open: RunOpenSegmentDTO?
    @RequiredKey public var nextStep: String?
    @RequiredKey public var pausedSince: String?
    public var segments: [TimingSegmentDTO]
    public var skipped: [String]
    public var pauses: [TimingPauseDTO]
    /// By lowercase event id.
    public var effects: [String: RunEventEffectDTO]
    @RequiredKey public var terminalId: String?
    @RequiredKey public var nextLapType: String?
    public var lapCount: Int
    public var marks: [TimingMarkDTO]
    /// The latest instant something happened in an open run (run-epic.md §1.6); null once closed.
    @RequiredKey public var lastActivityAt: String?

    enum CodingKeys: String, CodingKey {
        case status, open, segments, skipped, pauses, effects, marks
        case lastActivityAt = "last_activity_at"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case nextStep = "next_step"
        case pausedSince = "paused_since"
        case terminalId = "terminal_id"
        case nextLapType = "next_lap_type"
        case lapCount = "lap_count"
    }

    public init(
        status: String, startedAt: String, endedAt: String?, open: RunOpenSegmentDTO?, nextStep: String?,
        pausedSince: String?, segments: [TimingSegmentDTO], skipped: [String], pauses: [TimingPauseDTO],
        effects: [String: RunEventEffectDTO], terminalId: String?, nextLapType: String?, lapCount: Int,
        marks: [TimingMarkDTO] = [], lastActivityAt: String? = nil
    ) {
        self.marks = marks
        self.lastActivityAt = lastActivityAt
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
        self.terminalId = terminalId
        self.nextLapType = nextLapType
        self.lapCount = lapCount
    }

    /// The v2 fields are required on the wire. A run cached before fold v4 (store JSON) lacks
    /// them: no terminal id (it can't be reopened from here until the feed refreshes it), no lap
    /// types, and the lap count of its segments.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        startedAt = try c.decode(String.self, forKey: .startedAt)
        _endedAt = try c.decode(RequiredKey<String>.self, forKey: .endedAt)
        _open = try c.decode(RequiredKey<RunOpenSegmentDTO>.self, forKey: .open)
        _nextStep = try c.decode(RequiredKey<String>.self, forKey: .nextStep)
        _pausedSince = try c.decode(RequiredKey<String>.self, forKey: .pausedSince)
        segments = try c.decode([TimingSegmentDTO].self, forKey: .segments)
        skipped = try c.decode([String].self, forKey: .skipped)
        pauses = try c.decode([TimingPauseDTO].self, forKey: .pauses)
        effects = try c.decode([String: RunEventEffectDTO].self, forKey: .effects)
        let legacy = decoder.isStoredJSON && !c.contains(.lapCount)
        if legacy {
            _terminalId = RequiredKey(wrappedValue: nil)
            _nextLapType = RequiredKey(wrappedValue: nil)
            lapCount = segments.count { $0.kind == "lap" }
        } else {
            _terminalId = try c.decode(RequiredKey<String>.self, forKey: .terminalId)
            _nextLapType = try c.decode(RequiredKey<String>.self, forKey: .nextLapType)
            lapCount = try c.decode(Int.self, forKey: .lapCount)
        }
        marks = try c.added(.marks, decoder, default: [])
        _lastActivityAt = try c.added(.lastActivityAt, decoder)
    }
}

/// `RunOut`: getRun, an item of listRuns, and the `run` of a `RunEventResult`.
public struct RunDTO: Codable, Sendable, Hashable, WireResponse {
    public var id: String
    public var topicId: String
    public var version: Int
    public var status: String
    public var revision: Int
    public var startedAt: String
    @RequiredKey public var endedAt: String?
    public var edited: Bool
    public var events: [RunEventDTO]
    public var state: RunStateDTO
    public var aliases: [String]

    enum CodingKeys: String, CodingKey {
        case id, version, status, revision, edited, events, state, aliases
        case topicId = "topic_id"
        case startedAt = "started_at"
        case endedAt = "ended_at"
    }

    /// The state's `reopenId` (not on the wire) comes from the events: the open reopen
    /// transaction a discard would revert (`RunFold.openReopen`). So does `autoEnded`: the terminal
    /// is a stop the server sent (`RunFold.autoEnded`, run-epic.md §1.6).
    public func toDomain() throws -> Run {
        let events = try events.map { try $0.toDomain() }
        var state = try state.toDomain()
        state.reopenId = RunFold.openReopen(
            events: events.sorted { $0.arrival < $1.arrival }.map(\.event), effects: state.effects,
            status: state.status)
        state.autoEnded = RunFold.autoEnded(events: events.map(\.event), terminalId: state.terminalId)
        return Run(
            id: try .wire(id, "run.id"), topicId: try .wire(topicId, "run.topic_id"), version: version,
            status: try RunWire.status(status, "run.status"), revision: revision,
            startedAt: try RunWire.instant(startedAt, "run.started_at"),
            endedAt: try endedAt.map { try RunWire.instant($0, "run.ended_at") }, edited: edited, events: events,
            state: state, aliases: try aliases.map { try .wire($0, "run.aliases") })
    }
}

/// `RunEventResult`: the response of recordRunEvent.
public struct RunEventResultDTO: Codable, Sendable, Hashable, WireResponse {
    public struct Event: Codable, Sendable, Hashable {
        public var id: String
        public var effect: String
        @RequiredKey public var reason: String?
    }

    public var event: Event
    public var run: RunDTO
    @RequiredKey public var entry: EntryDTO?

    public func toDomain() throws -> RunEventResult {
        RunEventResult(
            eventId: event.id, effect: try RunWire.effect(event.effect, event.reason, "event"), run: try run.toDomain(),
            entry: try entry?.toDomain())
    }
}

// MARK: - Domain mapping

/// Parsing of the run wire values, failing with `ContractError`.
enum RunWire {
    static func instant(_ text: String, _ field: String) throws -> Int {
        guard let ms = RunInstant.parse(text) else { throw ContractError.invalid("\(field): not an instant: \(text)") }
        return ms
    }

    static func status(_ text: String, _ field: String) throws -> RunStatus {
        guard let status = RunStatus(rawValue: text) else { throw ContractError.invalid("\(field): \(text)") }
        return status
    }

    static func kind(_ text: String, step: String?, _ field: String) throws -> RunSegmentKind {
        guard let kind = RunSegmentKind(rawValue: text), (kind == .step) == (step != nil) else {
            throw ContractError.invalid("\(field): kind \(text) with step \(step ?? "null")")
        }
        return kind
    }

    static func openedBy(_ text: String?, _ field: String) throws -> RunOpenedBy? {
        guard let text else { return nil }
        guard let opened = RunOpenedBy(rawValue: text) else { throw ContractError.invalid("\(field): \(text)") }
        return opened
    }

    static func gap(_ text: String?, _ field: String) throws -> RunReopenGap? {
        guard let text else { return nil }
        guard let gap = RunReopenGap(rawValue: text) else { throw ContractError.invalid("\(field): \(text)") }
        return gap
    }

    static func effect(_ effect: String, _ reason: String?, _ field: String) throws -> RunEffect {
        switch (effect, reason) {
        case ("applied", nil): return .applied
        case ("void", let reason?):
            guard let reason = VoidReason(rawValue: reason) else {
                throw ContractError.invalid("\(field): unknown void reason \(reason)")
            }
            return .void(reason)
        default: throw ContractError.invalid("\(field): effect \(effect) with reason \(reason ?? "null")")
        }
    }
}

extension TimingSegmentDTO {
    public func toDomain() throws -> RunSegment {
        RunSegment(
            kind: try RunWire.kind(kind, step: step, "segment.kind"), step: step, label: label,
            startedAt: try RunWire.instant(startedAt, "segment.started_at"),
            endedAt: try RunWire.instant(endedAt, "segment.ended_at"), activeMs: activeMs, pausedMs: pausedMs,
            lapType: lapType, eventId: eventId, openedBy: try RunWire.openedBy(openedBy, "segment.opened_by"),
            excluded: excluded)
    }
}

extension TimingPauseDTO {
    public func toDomain() throws -> RunPause {
        RunPause(
            start: try RunWire.instant(start, "pause.start"), end: try RunWire.instant(end, "pause.end"), id: id,
            startId: startId, endId: endId)
    }
}

extension TimingDTO {
    public func toDomain() throws -> Timing {
        Timing(
            startedAt: try RunWire.instant(startedAt, "timing.started_at"),
            endedAt: try RunWire.instant(endedAt, "timing.ended_at"), activeMs: activeMs, pausedMs: pausedMs,
            complete: complete, edited: edited, segments: try segments.map { try $0.toDomain() }, skipped: skipped,
            pauses: try pauses.map { try $0.toDomain() }, terminalId: terminalId,
            marks: try marks.map { try $0.toDomain() }, autoEnded: autoEnded)
    }
}

extension RunEventDTO {
    public func toDomain() throws -> Run.StoredEvent {
        guard let type = RunEventType(rawValue: type) else { throw ContractError.invalid("run event type \(type)") }
        return Run.StoredEvent(
            event: RunEvent(
                id: id, type: type, at: try RunWire.instant(at, "run_event.at"), seg: seg, step: step, pauseId: pauseId,
                target: target, to: try to.map { try RunWire.instant($0, "run_event.to") }, lapType: lapType,
                label: label, kind: kind, excluded: excluded, gap: try RunWire.gap(gap, "run_event.gap"), auto: auto),
            arrival: arrival, effect: try RunWire.effect(effect, reason, "run_event \(id)"), source: source)
    }
}

extension RunOpenSegmentDTO {
    public func toDomain() throws -> RunOpenSegment {
        RunOpenSegment(
            index: index, kind: try RunWire.kind(kind, step: step, "open.kind"), step: step, label: label,
            startedAt: try RunWire.instant(startedAt, "open.started_at"), lapType: lapType, excluded: excluded,
            eventId: eventId, openedBy: try RunWire.openedBy(openedBy, "open.opened_by"))
    }
}

extension RunStateDTO {
    public func toDomain() throws -> RunState {
        RunState(
            status: try RunWire.status(status, "state.status"),
            startedAt: try RunWire.instant(startedAt, "state.started_at"),
            endedAt: try endedAt.map { try RunWire.instant($0, "state.ended_at") }, open: try open?.toDomain(),
            nextStep: nextStep, pausedSince: try pausedSince.map { try RunWire.instant($0, "state.paused_since") },
            segments: try segments.map { try $0.toDomain() }, skipped: skipped,
            pauses: try pauses.map { try $0.toDomain() },
            effects: try effects.mapValues { try RunWire.effect($0.effect, $0.reason, "state.effects") },
            terminalId: terminalId, nextLapType: nextLapType, lapCount: lapCount,
            marks: try marks.map { try $0.toDomain() },
            lastActivityAt: try lastActivityAt.map { try RunWire.instant($0, "state.last_activity_at") })
    }
}

// MARK: - From the domain

// The wire shapes of the domain values, for the store's JSON columns (`run.run_json`,
// `entry.timing_json`): `toDomain()` reads them back unchanged (every instant is a whole
// millisecond, which `RunInstant.format` writes exactly).

extension RunWire {
    /// `(effect, reason)` as the wire writes them.
    static func wire(_ effect: RunEffect) -> (effect: String, reason: String?) {
        switch effect {
        case .applied: ("applied", nil)
        case .void(let reason): ("void", reason.rawValue)
        }
    }
}

extension TimingSegmentDTO {
    public init(_ segment: RunSegment) {
        self.init(
            kind: segment.kind.rawValue, step: segment.step, label: segment.label,
            startedAt: RunInstant.format(segment.startedAt), endedAt: RunInstant.format(segment.endedAt),
            activeMs: segment.activeMs, pausedMs: segment.pausedMs, lapType: segment.lapType,
            eventId: segment.eventId, openedBy: segment.openedBy?.rawValue, excluded: segment.excluded)
    }
}

extension TimingPauseDTO {
    public init(_ pause: RunPause) {
        self.init(
            start: RunInstant.format(pause.start), end: RunInstant.format(pause.end), id: pause.id,
            startId: pause.startId, endId: pause.endId)
    }
}

extension TimingDTO {
    public init(_ timing: Timing) {
        self.init(
            startedAt: RunInstant.format(timing.startedAt), endedAt: RunInstant.format(timing.endedAt),
            activeMs: timing.activeMs, pausedMs: timing.pausedMs, complete: timing.complete, edited: timing.edited,
            segments: timing.segments.map(TimingSegmentDTO.init), skipped: timing.skipped,
            pauses: timing.pauses.map(TimingPauseDTO.init), terminalId: timing.terminalId,
            marks: timing.marks.map(TimingMarkDTO.init), autoEnded: timing.autoEnded)
    }
}

extension RunEventDTO {
    public init(_ stored: Run.StoredEvent) {
        let effect = RunWire.wire(stored.effect)
        self.init(
            id: stored.event.id, type: stored.event.type.rawValue, at: RunInstant.format(stored.event.at),
            seg: stored.event.seg, step: stored.event.step, pauseId: stored.event.pauseId, arrival: stored.arrival,
            effect: effect.effect, reason: effect.reason, source: stored.source, target: stored.event.target,
            to: stored.event.to.map(RunInstant.format), lapType: stored.event.lapType, label: stored.event.label,
            kind: stored.event.kind, excluded: stored.event.excluded, gap: stored.event.gap?.rawValue,
            auto: stored.event.auto)
    }
}

extension RunOpenSegmentDTO {
    public init(_ open: RunOpenSegment) {
        self.init(
            index: open.index, kind: open.kind.rawValue, step: open.step, label: open.label,
            startedAt: RunInstant.format(open.startedAt), lapType: open.lapType, excluded: open.excluded,
            eventId: open.eventId, openedBy: open.openedBy?.rawValue)
    }
}

extension RunStateDTO {
    public init(_ state: RunState) {
        self.init(
            status: state.status.rawValue, startedAt: RunInstant.format(state.startedAt),
            endedAt: state.endedAt.map(RunInstant.format), open: state.open.map(RunOpenSegmentDTO.init),
            nextStep: state.nextStep, pausedSince: state.pausedSince.map(RunInstant.format),
            segments: state.segments.map(TimingSegmentDTO.init), skipped: state.skipped,
            pauses: state.pauses.map(TimingPauseDTO.init),
            effects: state.effects.mapValues { effect in
                let wire = RunWire.wire(effect)
                return RunEventEffectDTO(effect: wire.effect, reason: wire.reason)
            }, terminalId: state.terminalId, nextLapType: state.nextLapType, lapCount: state.lapCount,
            marks: state.marks.map(TimingMarkDTO.init), lastActivityAt: state.lastActivityAt.map(RunInstant.format))
    }
}

extension RunDTO {
    public init(_ run: Run) {
        self.init(
            id: run.id.wireString, topicId: run.topicId.wireString, version: run.version, status: run.status.rawValue,
            revision: run.revision, startedAt: RunInstant.format(run.startedAt),
            endedAt: run.endedAt.map(RunInstant.format), edited: run.edited, events: run.events.map(RunEventDTO.init),
            state: RunStateDTO(run.state), aliases: run.aliases.map(\.wireString))
    }
}

// MARK: - Requests

/// `RunEventIn` (recordRunEvent request). Only the fields its type uses are sent (timers.md §3.2).
public struct RunEventInDTO: Codable, Sendable, Hashable {
    public var id: String
    public var type: String
    public var at: String
    public var seg: Int?
    public var step: String?
    public var pauseId: String?
    /// A reopen's or remove's target (timers2.md §7.1); nil for a reopen means "the current
    /// terminal".
    public var target: String?
    /// A move's new instant for its target (lap-move.md §3.2); nil for every other type.
    public var to: String?
    /// Fold v6 (run-epic.md §1.1), each sent only when set, so a tap that uses none of them is
    /// the level-3 request: a lap's named type; a mark's label and kind; an exclude's flag; a
    /// reopen's gap ("active" for Carry on).
    public var lapType: String?
    public var label: String?
    public var kind: String?
    public var excluded: Bool?
    public var gap: String?
    public var topicId: String?
    public var version: Int?
    public var answers: [String: WireAnswer?]?
    public var notes: String?
    public var meta: [String: String]?
    public var source: String?
    public var device: Device?

    public struct Device: Codable, Sendable, Hashable {
        public var apnsToken: String
        public var liveActivity: Bool

        public init(apnsToken: String, liveActivity: Bool) {
            self.apnsToken = apnsToken
            self.liveActivity = liveActivity
        }

        enum CodingKeys: String, CodingKey {
            case apnsToken = "apns_token"
            case liveActivity = "live_activity"
        }
    }

    public init(
        id: String, type: String, at: String, seg: Int? = nil, step: String? = nil, pauseId: String? = nil,
        target: String? = nil, to: String? = nil, lapType: String? = nil, label: String? = nil,
        kind: String? = nil, excluded: Bool? = nil, gap: String? = nil, topicId: String? = nil, version: Int? = nil,
        answers: [String: WireAnswer?]? = nil, notes: String? = nil,
        meta: [String: String]? = nil, source: String? = nil, device: Device? = nil
    ) {
        self.id = id
        self.type = type
        self.at = at
        self.seg = seg
        self.step = step
        self.pauseId = pauseId
        self.target = target
        self.to = to
        self.lapType = lapType
        self.label = label
        self.kind = kind
        self.excluded = excluded
        self.gap = gap
        self.topicId = topicId
        self.version = version
        self.answers = answers
        self.notes = notes
        self.meta = meta
        self.source = source
        self.device = device
    }

    enum CodingKeys: String, CodingKey {
        case id, type, at, seg, step, version, answers, notes, meta, source, device, target, to
        case label, kind, excluded, gap
        case lapType = "lap_type"
        case pauseId = "pause_id"
        case topicId = "topic_id"
    }
}

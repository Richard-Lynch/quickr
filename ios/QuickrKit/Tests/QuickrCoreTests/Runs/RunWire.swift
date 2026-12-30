import Foundation
import QuickrCore

// The vectors' wire shapes (shared/fixtures/run-fold-vectors.json, timing-stats-vectors.json),
// decoded as plain strings, and the domain models written back in that shape, so a case compares
// whole: every instant in the server's form (`RunInstant.format`).

enum RunWire {
    struct Step: Codable, Equatable {
        var key: String
        var label: String

        var domain: TopicTimer.Step { TopicTimer.Step(key: key, label: label) }
    }

    /// A vector timer set (`timer_sets`, fold v4): steps and lap types only.
    struct Timer: Decodable {
        var steps: [Step]
        var laps: [Step]

        var domain: TopicTimer {
            TopicTimer(steps: steps.map(\.domain), laps: laps.map { TopicTimer.LapType(key: $0.key, label: $0.label) })
        }
    }

    struct Event: Decodable {
        var id: String
        var type: String
        var at: String
        var seg: Int?
        var step: String?
        var pauseId: String?
        var target: String?
        /// A move's new instant (fold v5, lap-move.md §3.2).
        var to: String?
        /// Fold v6 (run-epic.md §1.1).
        var lapType: String?
        var label: String?
        var kind: String?
        var excluded: Bool?
        var gap: String?
        var auto: Bool?

        enum CodingKeys: String, CodingKey {
            case id, type, at, seg, step, target, to, label, kind, excluded, gap, auto
            case pauseId = "pause_id"
            case lapType = "lap_type"
        }

        func domain() throws -> RunEvent {
            guard let type = RunEventType(rawValue: type) else { throw WireError("event type \(type)") }
            guard let at = RunInstant.parse(at) else { throw WireError("instant \(at)") }
            return RunEvent(
                id: id, type: type, at: at, seg: seg, step: step, pauseId: pauseId, target: target,
                to: try to.map(instant), lapType: lapType, label: label, kind: kind, excluded: excluded,
                gap: try gap.map { raw in
                    guard let gap = RunReopenGap(rawValue: raw) else { throw WireError("gap \(raw)") }
                    return gap
                }, auto: auto)
        }
    }

    struct Frozen: Decodable {
        var after: Int
        var reason: String

        func domain() throws -> RunFrozen {
            guard let reason = VoidReason(rawValue: reason) else { throw WireError("reason \(reason)") }
            return RunFrozen(after: after, reason: reason)
        }
    }

    struct Effect: Codable, Equatable {
        var effect: String
        var reason: String?

        init(_ effect: RunEffect) {
            self.effect = effect == .applied ? "applied" : "void"
            reason = effect.reason?.rawValue
        }
    }

    struct Pause: Codable, Equatable {
        var start: String
        var end: String
        var id: String?
        /// The edges' provenance (fold v5, lap-move.md §3.2); absent on a pre-v5 stored timing.
        var startId: String?
        var endId: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case start, end, id
            case startId = "start_id"
            case endId = "end_id"
        }

        init(_ p: RunPause) {
            start = RunInstant.format(p.start)
            end = RunInstant.format(p.end)
            id = p.id
            startId = p.startId
            endId = p.endId
        }

        func domain() throws -> RunPause {
            RunPause(start: try instant(start), end: try instant(end), id: id, startId: startId, endId: endId)
        }
    }

    struct Segment: Codable, Equatable {
        var kind: String
        var step: String?
        var label: String
        var startedAt: String
        var endedAt: String
        var activeMs: Int
        var pausedMs: Int
        var lapType: String?
        var eventId: String?
        var openedBy: String?
        var excluded: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case kind, step, label, excluded
            case startedAt = "started_at"
            case endedAt = "ended_at"
            case activeMs = "active_ms"
            case pausedMs = "paused_ms"
            case lapType = "lap_type"
            case eventId = "event_id"
            case openedBy = "opened_by"
        }

        /// `excluded` is absent on a stored pre-v6 timing (the vectors' `timings[].stored`).
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            step = try c.decodeIfPresent(String.self, forKey: .step)
            label = try c.decode(String.self, forKey: .label)
            startedAt = try c.decode(String.self, forKey: .startedAt)
            endedAt = try c.decode(String.self, forKey: .endedAt)
            activeMs = try c.decode(Int.self, forKey: .activeMs)
            pausedMs = try c.decode(Int.self, forKey: .pausedMs)
            lapType = try c.decodeIfPresent(String.self, forKey: .lapType)
            eventId = try c.decodeIfPresent(String.self, forKey: .eventId)
            openedBy = try c.decodeIfPresent(String.self, forKey: .openedBy)
            excluded = try c.decodeIfPresent(Bool.self, forKey: .excluded) ?? false
        }

        init(_ s: RunSegment) {
            kind = s.kind.rawValue
            step = s.step
            label = s.label
            startedAt = RunInstant.format(s.startedAt)
            endedAt = RunInstant.format(s.endedAt)
            activeMs = s.activeMs
            pausedMs = s.pausedMs
            lapType = s.lapType
            eventId = s.eventId
            openedBy = s.openedBy?.rawValue
            excluded = s.excluded
        }

        func domain() throws -> RunSegment {
            guard let kind = RunSegmentKind(rawValue: kind) else { throw WireError("kind \(kind)") }
            let opened = try openedBy.map { raw in
                guard let o = RunOpenedBy(rawValue: raw) else { throw WireError("opened_by \(raw)") }
                return o
            }
            return RunSegment(
                kind: kind, step: step, label: label, startedAt: try instant(startedAt), endedAt: try instant(endedAt),
                activeMs: activeMs, pausedMs: pausedMs, lapType: lapType, eventId: eventId, openedBy: opened,
                excluded: excluded)
        }
    }

    struct Open: Codable, Equatable {
        var index: Int
        var kind: String
        var step: String?
        var label: String
        var startedAt: String
        var lapType: String?
        var excluded: Bool
        var eventId: String?
        var openedBy: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
            case index, kind, step, label, excluded
            case startedAt = "started_at"
            case lapType = "lap_type"
            case eventId = "event_id"
            case openedBy = "opened_by"
        }

        init(_ o: RunOpenSegment) {
            index = o.index
            kind = o.kind.rawValue
            step = o.step
            label = o.label
            startedAt = RunInstant.format(o.startedAt)
            lapType = o.lapType
            excluded = o.excluded
            eventId = o.eventId
            openedBy = o.openedBy?.rawValue
        }
    }

    struct Mark: Codable, Equatable {
        var id: String
        var at: String
        var label: String?
        var kind: String

        enum CodingKeys: String, CodingKey, CaseIterable { case id, at, label, kind }

        init(_ m: RunMark) {
            id = m.id
            at = RunInstant.format(m.at)
            label = m.label
            kind = m.kind
        }

        func domain() throws -> RunMark { RunMark(id: id, at: try instant(at), label: label, kind: kind) }
    }

    struct State: Codable, Equatable {
        var status: String
        var startedAt: String
        var endedAt: String?
        var open: Open?
        var nextStep: String?
        var pausedSince: String?
        var segments: [Segment]
        var skipped: [String]
        var pauses: [Pause]
        var effects: [String: Effect]
        var terminalId: String?
        var nextLapType: String?
        var lapCount: Int
        var marks: [Mark]
        var lastActivityAt: String?

        enum CodingKeys: String, CodingKey, CaseIterable {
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

        init(_ s: RunState) {
            status = s.status.rawValue
            startedAt = RunInstant.format(s.startedAt)
            endedAt = s.endedAt.map(RunInstant.format)
            open = s.open.map(Open.init)
            nextStep = s.nextStep
            pausedSince = s.pausedSince.map(RunInstant.format)
            segments = s.segments.map(Segment.init)
            skipped = s.skipped
            pauses = s.pauses.map(Pause.init)
            effects = s.effects.mapValues(Effect.init)
            terminalId = s.terminalId
            nextLapType = s.nextLapType
            lapCount = s.lapCount
            marks = s.marks.map(Mark.init)
            lastActivityAt = s.lastActivityAt.map(RunInstant.format)
        }
    }

    struct WireTiming: Codable, Equatable {
        var startedAt: String
        var endedAt: String
        var activeMs: Int
        var pausedMs: Int
        var complete: Bool
        var edited: Bool
        var segments: [Segment]
        var skipped: [String]
        var pauses: [Pause]
        var terminalId: String?
        var marks: [Mark]
        var autoEnded: Bool

        enum CodingKeys: String, CodingKey, CaseIterable {
            case complete, edited, segments, skipped, pauses, marks
            case autoEnded = "auto_ended"
            case terminalId = "terminal_id"
            case startedAt = "started_at"
            case endedAt = "ended_at"
            case activeMs = "active_ms"
            case pausedMs = "paused_ms"
        }

        /// `marks` and `auto_ended` are absent on a stored pre-v6 timing (`timings[].stored`).
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            startedAt = try c.decode(String.self, forKey: .startedAt)
            endedAt = try c.decode(String.self, forKey: .endedAt)
            activeMs = try c.decode(Int.self, forKey: .activeMs)
            pausedMs = try c.decode(Int.self, forKey: .pausedMs)
            complete = try c.decode(Bool.self, forKey: .complete)
            edited = try c.decode(Bool.self, forKey: .edited)
            segments = try c.decode([Segment].self, forKey: .segments)
            skipped = try c.decode([String].self, forKey: .skipped)
            pauses = try c.decode([Pause].self, forKey: .pauses)
            terminalId = try c.decodeIfPresent(String.self, forKey: .terminalId)
            marks = try c.decodeIfPresent([Mark].self, forKey: .marks) ?? []
            autoEnded = try c.decodeIfPresent(Bool.self, forKey: .autoEnded) ?? false
        }

        init(_ t: Timing) {
            startedAt = RunInstant.format(t.startedAt)
            endedAt = RunInstant.format(t.endedAt)
            activeMs = t.activeMs
            pausedMs = t.pausedMs
            complete = t.complete
            edited = t.edited
            segments = t.segments.map(Segment.init)
            skipped = t.skipped
            pauses = t.pauses.map(Pause.init)
            terminalId = t.terminalId
            marks = t.marks.map(Mark.init)
            autoEnded = t.autoEnded
        }

        func domain() throws -> Timing {
            Timing(
                startedAt: try instant(startedAt), endedAt: try instant(endedAt), activeMs: activeMs,
                pausedMs: pausedMs, complete: complete, edited: edited, segments: try segments.map { try $0.domain() },
                skipped: skipped, pauses: try pauses.map { try $0.domain() }, terminalId: terminalId,
                marks: try marks.map { try $0.domain() }, autoEnded: autoEnded)
        }
    }

    struct WireError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    static func instant(_ text: String) throws -> Int {
        guard let ms = RunInstant.parse(text) else { throw WireError("instant \(text)") }
        return ms
    }
}

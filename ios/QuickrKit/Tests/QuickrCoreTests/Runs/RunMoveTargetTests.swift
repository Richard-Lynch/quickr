import Foundation
import QuickrCore
import QuickrTestSupport
import Testing

/// lap-move.md §3.3, §3.5 (B3): `RunFold.moveTargets`, the windows the clients offer (the sheet's
/// range), agree with the fold that judges the move. Every fold vector's move is checked against
/// the targets of the events before it, and a few cases pin the walls, the provenance and the
/// strict, "now"-capped range.
@Suite struct RunMoveTargetTests {
    static let runId = "0a000000-0000-4000-8000-000000000000"
    static let t0 = RunInstant.parse("2026-10-23T08:00:00Z")!

    static func s(_ seconds: Double) -> Int { t0 + Int(seconds * 1000) }

    static func e(
        _ n: Int, _ type: RunEventType, _ seconds: Double, seg: Int? = nil, pause: Int? = nil, target: Int? = nil,
        to: Double? = nil
    ) -> RunEvent {
        RunEvent(
            id: id(n), type: type, at: s(seconds), seg: seg, pauseId: pause.map(id), target: target.map(id),
            to: to.map(s))
    }

    static func id(_ n: Int) -> String { String(format: "0e000000-0000-4000-8000-%012d", n) }

    static let start = RunEvent(id: runId, type: .start, at: t0)
    static let stopwatch = TopicTimer(steps: [])

    static func targets(_ events: [RunEvent]) throws -> [RunMoveTarget] {
        try RunFold.moveTargets(runId: runId, timer: stopwatch, events: [start] + events)
    }

    /// Every vector move whose case has nothing but moves after it (so no later tap changes its
    /// window): the fold applies it exactly when a target of the events before it accepts it, voids
    /// it `out_of_range` when the target exists and refuses it, and `no_target`/`deleted` when
    /// there is no such target.
    @Test func everyVectorMoveAgreesWithTheTargetsBeforeIt() throws {
        let vectors = try RunFoldVectorTests.load()
        var checked = 0
        for c in vectors.all where c.frozen == nil {
            let timer = try #require(vectors.timerSets[c.timer]).domain
            let events = try c.events.map { try $0.domain() }
            for (i, move) in events.enumerated() where move.type == .move {
                guard events[(i + 1)...].allSatisfy({ $0.type == .move }),
                    let effect = c.expected.state.effects[move.id.lowercased()],
                    let to = move.to
                else { continue }
                let before = try RunFold.moveTargets(
                    runId: vectors.meta.runId, timer: timer, events: Array(events[..<i]))
                let target = before.target(id: move.target ?? "")
                switch (effect.effect, effect.reason) {
                case ("applied", _):
                    #expect(target?.accepts(to, stampedAt: move.at) == true, "\(c.name) #\(i)")
                case ("void", "out_of_range"):
                    #expect(target != nil, "\(c.name) #\(i): a target")
                    #expect(target?.accepts(to, stampedAt: move.at) == false, "\(c.name) #\(i)")
                case ("void", "no_target"), ("void", "deleted"):
                    #expect(target == nil, "\(c.name) #\(i): \(effect.reason ?? "")")
                default:
                    Issue.record("\(c.name) #\(i): \(effect)")
                }
                checked += 1
            }
        }
        #expect(checked >= 40)
    }

    @Test("the boundaries of a stopwatch: neighbours, the start and the stop, strict; the open one by now")
    func boundaryWindows() throws {
        let open = try Self.targets([Self.e(1, .lap, 60, seg: 0), Self.e(2, .lap, 90, seg: 1)])
        let lap1 = try #require(open.target(for: .segmentStart(1)))
        #expect((lap1.target, lap1.at, lap1.lo, lap1.hi) == (Self.id(1), Self.s(60), Self.s(0), Self.s(90)))
        #expect(lap1.range(now: Self.s(100)) == (Self.s(0) + 1)...(Self.s(90) - 1))
        #expect(lap1.accepts(Self.s(0) + 1, stampedAt: Self.s(100)))
        #expect(!lap1.accepts(Self.s(90), stampedAt: Self.s(100)))
        let lap2 = try #require(open.target(for: .segmentStart(2)))
        #expect(lap2.hi == Self.t0 + RunFold.maxRunMs + 1, "only the 7-day limit, and now")
        #expect(lap2.range(now: Self.s(100)) == (Self.s(60) + 1)...Self.s(100), "capped by the move's own at")
        #expect(!lap2.accepts(Self.s(101), stampedAt: Self.s(100)))
        #expect(lap2.range(now: Self.s(60)) == nil, "empty")
        let stopped = try Self.targets([
            Self.e(1, .lap, 60, seg: 0), Self.e(2, .lap, 90, seg: 1), Self.e(3, .stop, 120),
        ])
        #expect(stopped.target(for: .segmentStart(2))?.hi == Self.s(120), "the stop bounds the last")
        // Fold v6 (run-epic.md §1.5): the terminal stop and the run's start are targets too.
        let end = try #require(stopped.target(for: .runEnd))
        #expect((end.target, end.at, end.lo) == (Self.id(3), Self.s(120), Self.s(90)), "after the last boundary")
        #expect(end.hi == Self.t0 + RunFold.maxRunMs + 1, "the run stays within 7 days")
        #expect(end.accepts(Self.s(130), stampedAt: Self.s(200)) && !end.accepts(Self.s(90), stampedAt: Self.s(200)))
        let begin = try #require(stopped.target(for: .runStart))
        #expect((begin.target, begin.at, begin.hi) == (Self.runId, Self.t0, Self.s(60)), "before the first boundary")
        #expect(begin.lo == Self.t0 - RunFold.startMoveBackMs, "at most 24 hours before the original start")
        let only = try Self.targets([])
        #expect(only.map(\.edge) == [.runStart], "an open run with no boundary: only its start, by now")
        #expect(only.first?.hi == nil)
    }

    @Test("an applied mark is a target inside the run; a removed one isn't")
    func markTargets() throws {
        let mark = RunEvent(id: Self.id(1), type: .mark, at: Self.s(30), label: "a")
        let targets = try Self.targets([mark, Self.e(2, .stop, 100)])
        let found = try #require(targets.target(for: .mark(Self.id(1))))
        #expect((found.at, found.lo, found.hi) == (Self.s(30), Self.t0, Self.s(100)))
        let removed = try Self.targets([mark, Self.e(2, .remove, 40, target: 1)])
        #expect(removed.target(for: .mark(Self.id(1))) == nil)
    }

    @Test("run-epic §1.5 · the start, the stop and a mark move to before the move's stamp; a boundary may equal it")
    func startStopAndMarkAreStrictlyBeforeTheStamp() throws {
        let mark = RunEvent(id: Self.id(9), type: .mark, at: Self.s(30), label: "a")
        let events = [Self.e(1, .lap, 60, seg: 0), mark, Self.e(3, .stop, 120)]
        let targets = try Self.targets(events)
        let now = Self.s(150)
        // The fold's verdict on a move of `target` to the move's own stamp.
        func foldAtStamp(_ target: String) throws -> RunEffect? {
            let move = RunEvent(id: Self.id(20), type: .move, at: now, target: target, to: now)
            let state = try RunFold.fold(
                runId: Self.runId, timer: Self.stopwatch, events: [Self.start] + events + [move])
            return state.effects[Self.id(20)]
        }
        let stop = try #require(targets.target(for: .runEnd))
        #expect(stop.range(now: now)?.upperBound == now - 1)
        #expect(!stop.accepts(now, stampedAt: now) && stop.accepts(now - 1, stampedAt: now))
        #expect(try foldAtStamp(Self.id(3)) == .void(.outOfRange), "as the fold judges it")
        // An open run: its start and its mark are bounded by the stamp alone.
        let open = try Self.targets([mark])
        let begin = try #require(open.target(for: .runStart))
        #expect(begin.range(now: now)?.upperBound == now - 1)
        #expect(!begin.accepts(now, stampedAt: now) && begin.accepts(now - 1, stampedAt: now))
        let marked = try #require(open.target(for: .mark(Self.id(9))))
        #expect(marked.range(now: now)?.upperBound == now - 1)
        #expect(!marked.accepts(now, stampedAt: now) && marked.accepts(now - 1, stampedAt: now))
        // A boundary keeps `to ≤ at`.
        let lap = try #require(try Self.targets([Self.e(1, .lap, 60, seg: 0)]).target(for: .segmentStart(1)))
        #expect(lap.range(now: now)?.upperBound == now)
        #expect(lap.accepts(now, stampedAt: now))
    }

    @Test("gaps are walls: a lap after a stop/reopen can't cross back into or over the gap")
    func gapWalls() throws {
        let targets = try Self.targets([
            Self.e(1, .lap, 60, seg: 0), Self.e(2, .stop, 100), Self.e(3, .reopen, 150, target: 2),
            Self.e(4, .lap, 180, seg: 1),
        ])
        let lap4 = try #require(targets.target(for: .segmentStart(2)))
        #expect(lap4.lo == Self.s(150), "the gap's reopen, not Lap 1")
        let lap1 = try #require(targets.target(for: .segmentStart(1)))
        #expect(lap1.hi == Self.s(100), "the gap's stop, not Lap 2")
        #expect(targets.target(id: Self.id(2)) == nil && targets.target(id: Self.id(3)) == nil, "gap edges")
    }

    @Test("provenance: a user pause a gap took over moves at its start (up to S.at), never at its end")
    func takeoverProvenance() throws {
        let targets = try Self.targets([
            Self.e(1, .pause, 30), Self.e(2, .stop, 60), Self.e(3, .reopen, 90, target: 2),
        ])
        let start = try #require(targets.target(for: .pauseStart(0)))
        #expect(start.target == Self.id(1))
        #expect((start.lo, start.hi) == (Self.s(0), Self.s(60)))
        #expect(targets.target(for: .pauseEnd(0)) == nil, "the gap's resume ended it")
        #expect(targets.target(id: Self.id(2)) == nil, "the owner (Pause.id) is never the target")
    }

    @Test("a closed user pause: both edges, each bounded by the other and its neighbours")
    func pauseEdges() throws {
        let targets = try Self.targets([
            Self.e(1, .pause, 30), Self.e(2, .resume, 40, pause: 1), Self.e(3, .pause, 70),
            Self.e(4, .resume, 80, pause: 3),
        ])
        let end = try #require(targets.target(for: .pauseEnd(0)))
        #expect((end.target, end.lo, end.hi) == (Self.id(2), Self.s(30), Self.s(70)))
        let start = try #require(targets.target(for: .pauseStart(1)))
        #expect((start.target, start.lo, start.hi) == (Self.id(3), Self.s(40), Self.s(80)))
        let open = try Self.targets([Self.e(1, .pause, 30)]).target(for: .pauseStart(0))
        #expect(open?.hi == Self.t0 + RunFold.maxRunMs + 1, "open pause")
    }

    @Test("the opener of the open segment: the run for segment 0, the lap after; nil once stopped")
    func openerId() throws {
        func opener(_ events: [RunEvent]) throws -> String? {
            try RunFold.openerId(runId: Self.runId, timer: Self.stopwatch, events: [Self.start] + events)
        }
        #expect(try opener([]) == Self.runId)
        #expect(try opener([Self.e(1, .lap, 60, seg: 0)]) == Self.id(1))
        let moved = [Self.e(1, .lap, 60, seg: 0), Self.e(2, .move, 70, target: 1, to: 50)]
        #expect(try opener(moved) == Self.id(1), "a move keeps the opener")
        #expect(try opener([Self.e(1, .lap, 60, seg: 0), Self.e(2, .stop, 70)]) == nil)
    }
}

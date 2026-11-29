import Foundation
import QuickrCore
import QuickrTestSupport
import Testing

/// lap-move.md §2.2, §5.1: Swift/Python parity for backdated taps. Every case in
/// shared/fixtures/run-backdate-vectors.json (generated from backend/app/services/run_backdate.py
/// by `make vectors`) gives the same `offered`, floor, range, `seg` and checks here (each check
/// bounded, and its `why`: the same check without the range). One test walks every case, so none
/// can be filtered out or skipped.
@Suite struct RunBackdateVectorTests {
    struct Vectors: Decodable {
        struct Meta: Decodable {
            var runId: String
            var tapId: String
            var maxRunMs: Int
            var generatorVersion: Int

            enum CodingKeys: String, CodingKey {
                case runId = "run_id"
                case tapId = "tap_id"
                case maxRunMs = "max_run_ms"
                case generatorVersion = "generator_version"
            }
        }

        struct Outcome: Decodable, Equatable {
            var failure: String?
            var eventId: String?

            enum CodingKeys: String, CodingKey {
                case failure
                case eventId = "event_id"
            }

            init(failure: String?, eventId: String?) {
                self.failure = failure
                self.eventId = eventId
            }

            init(_ check: RunBackdate.Check) {
                self.init(failure: check.failure?.rawValue, eventId: check.eventId)
            }
        }

        struct CheckCase: Decodable {
            var at: String
            var failure: String?
            var eventId: String?
            var why: Outcome?

            enum CodingKeys: String, CodingKey {
                case at, failure, why
                case eventId = "event_id"
            }
        }

        struct Expected: Decodable {
            var offered: Bool
            var floor: String
            var range: [String]?
            var seg: Int?
            var checks: [CheckCase]
        }

        struct Case: Decodable {
            var name: String
            var kind: String
            var timer: String
            var now: String
            var alertFloor: String?
            var events: [RunWire.Event]
            var expected: Expected

            enum CodingKeys: String, CodingKey {
                case name, kind, timer, now, events, expected
                case alertFloor = "alert_floor"
            }
        }

        var meta: Meta
        var timerSets: [String: RunWire.Timer]
        var cases: [Case]

        enum CodingKeys: String, CodingKey {
            case meta, cases
            case timerSets = "timer_sets"
        }
    }

    static func load() throws -> Vectors {
        try JSONDecoder().decode(Vectors.self, from: Fixtures.data("run-backdate-vectors.json"))
    }

    @Test func casesHaveUniqueNamesAndTheSameLimit() throws {
        let vectors = try Self.load()
        #expect(vectors.cases.count >= 26)
        #expect(vectors.meta.generatorVersion == 1)
        #expect(Set(vectors.cases.map(\.name)).count == vectors.cases.count)
        #expect(vectors.meta.maxRunMs == RunFold.maxRunMs)
        #expect(vectors.cases.contains { $0.alertFloor != nil }, "alert_floor is exercised")
        #expect(Set(vectors.cases.map(\.kind)) == Set(RunBackdate.Kind.allCases.map(\.rawValue)))
    }

    @Test func everyCaseMatchesTheReference() throws {
        let vectors = try Self.load()
        let runId = vectors.meta.runId
        var ran: [String] = []
        var checks = 0
        for c in vectors.cases {
            let timer = try #require(vectors.timerSets[c.timer], "\(c.name): unknown timer set \(c.timer)").domain
            let kind = try #require(RunBackdate.Kind(rawValue: c.kind), "\(c.name): kind \(c.kind)")
            let events = try c.events.map { try $0.domain() }
            let now = try RunWire.instant(c.now)
            let alertFloor = try c.alertFloor.map(RunWire.instant)
            let state = try RunFold.fold(runId: runId, timer: timer, events: events)

            #expect(RunBackdate.offered(kind, state) == c.expected.offered, "\(c.name): offered")
            let floor = RunBackdate.floor(kind, state: state, events: events, alertFloor: alertFloor)
            #expect(RunInstant.format(floor) == c.expected.floor, "\(c.name): floor")
            let range = RunBackdate.range(kind, state: state, events: events, now: now, alertFloor: alertFloor)
            #expect(
                range.map { [RunInstant.format($0.lowerBound), RunInstant.format($0.upperBound)] } == c.expected.range,
                "\(c.name): range")

            for check in c.expected.checks {
                let at = try RunWire.instant(check.at)
                let tap = RunBackdate.candidate(kind, id: vectors.meta.tapId, at: at, state: state)
                #expect(tap.seg == c.expected.seg, "\(c.name): seg")
                let bounded = try RunBackdate.check(
                    runId: runId, timer: timer, events: events, tap: tap, now: now, alertFloor: alertFloor)
                #expect(
                    Vectors.Outcome(bounded) == Vectors.Outcome(failure: check.failure, eventId: check.eventId),
                    "\(c.name) @ \(check.at): bounded")
                let why = try RunBackdate.check(
                    runId: runId, timer: timer, events: events, tap: tap, now: now, alertFloor: alertFloor,
                    bounded: false)
                let expectedWhy = check.why ?? Vectors.Outcome(failure: check.failure, eventId: check.eventId)
                #expect(Vectors.Outcome(why) == expectedWhy, "\(c.name) @ \(check.at): why")
                // The floor is sufficient (§2.2): every instant in the range passes the check.
                if let range, range.contains(at) { #expect(bounded.ok, "\(c.name) @ \(check.at): in range") }
                checks += 1
            }
            ran.append(c.name)
        }
        #expect(ran == vectors.cases.map(\.name), "every case ran")
        #expect(checks >= 3 * 20, "every case carries its in-range checks")
    }
}

import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// G1 (sync-protocol.md §13.2): every recorded response decodes into its DTO and maps to the
/// domain, every fixture's operation is in the endpoint table, and every JSON endpoint has a
/// fixture. A fixture without a DTO mapping fails here.
@Suite(.timeLimit(.minutes(5))) struct FixtureCoverageTests {
    @Test(arguments: try Fixtures.apiNames())
    func responseDecodesAndMaps(name: String) throws {
        let fixture = try Fixtures.api(name)
        let endpoint = try #require(Endpoints.named(fixture.operationId), "no endpoint for \(fixture.operationId)")
        #expect(endpoint.method.rawValue == fixture.method)
        let path = String(fixture.path.prefix { $0 != "?" })
        #expect(matches(path, template: endpoint.pathTemplate), "\(path) vs \(endpoint.pathTemplate)")

        var problem: Problem?
        if fixture.isSuccess {
            _ = try endpoint.decodeResponse(fixture.body ?? Data("null".utf8))
        } else {
            problem = try Endpoints.decodeProblem(try #require(fixture.body))
            #expect(problem?.detail.isEmpty == false)
            if case .unknown(let code) = problem?.code { Issue.record("unknown problem code \(code) in \(name)") }
        }

        // Request bodies decode into the request DTOs, except the ones the server rejected as
        // malformed: the DTOs must refuse those too (for example a naive `captured_at`).
        if let body = fixture.requestBody {
            #expect(endpoint.hasRequestBody, "\(name) sends a body to an endpoint without one")
            if problem?.code == .invalidRequest {
                #expect(throws: (any Error).self) { try endpoint.decodeRequestBody(body) }
            } else {
                _ = try endpoint.decodeRequestBody(body)
            }
        }
    }

    /// Every key of every response object is required in `openapi.json` (nullable ones too), so
    /// a response missing any one of them must fail to decode, never default to nil (sync §2.2).
    /// Free-form maps (`meta`, `option_counts`, `json_schema`, a run's `effects`, a timing series
    /// point's `steps` and `lap_types`, `/health`) have no required keys.
    @Test(arguments: try Fixtures.apiNames().filter { $0 != "health" })
    func responseMissingAnyKeyFailsToDecode(name: String) throws {
        let fixture = try Fixtures.api(name)
        guard fixture.isSuccess, let body = fixture.body else { return }
        let endpoint = try #require(Endpoints.named(fixture.operationId))
        let root = try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
        let variants = Self.withOneKeyRemoved(root, path: "")
        for (path, variant) in variants where !Self.optionalOnTheWire(path) {
            let data = try JSONSerialization.data(withJSONObject: variant, options: .fragmentsAllowed)
            #expect(throws: (any Error).self, "\(name): decoded without \(path)") {
                try endpoint.decodeResponse(data)
            }
        }
        if fixture.operationId != "sendTestPush" && fixture.operationId != "getPushConfig" {
            #expect(!variants.isEmpty || name.hasPrefix("delete"))
        }
    }

    /// Required-but-nullable keys accept `null`.
    @Test func requiredNullableKeysAcceptNull() throws {
        let body = try #require(try Fixtures.api("getTopic").body)
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let timed = try #require(try Endpoints.getTopic.erased.decodeResponse(body) as? Topic)
        #expect(timed.timer?.steps.map(\.key) == ["pour", "drink"])
        for key in ["schedule", "schedule_updated_at", "archived_at", "last_captured_at", "due", "timer"] {
            object[key] = NSNull()
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        let topic = try Endpoints.getTopic.erased.decodeResponse(data) as? Topic
        #expect(topic?.schedule == nil && topic?.due == nil && topic?.archivedAt == nil && topic?.timer == nil)
    }

    /// getTopicTiming of a topic with lap types (timers2.md §7.4): the rows and each point's sums.
    @Test func timingCarriesLapTypes() throws {
        let body = try #require(try Fixtures.api("getTopicTiming.lap_types").body)
        let timing = try #require(try Endpoints.getTopicTiming.erased.decodeResponse(body) as? TopicTimingDTO)
        #expect(timing.lapTypes.map(\.key) == ["run", "rest"])
        #expect(timing.lapTypes.map(\.laps) == [2, 1])
        #expect(timing.series.first?.lapTypes == ["run": 270_000, "rest": 30_000])
        let untyped = try #require(try Fixtures.api("getTopicTiming").body)
        #expect(try JSONDecoder().decode(TopicTimingDTO.self, from: untyped).lapTypes.isEmpty)
    }

    /// A summary carries its current version's timer (timers.md §2.1); null when untimed.
    @Test func topicSummaryCarriesTheTimer() throws {
        let body = try #require(try Fixtures.api("listTopics").body)
        let page = try #require(try Endpoints.listTopics.erased.decodeResponse(body) as? Page<TopicSummary>)
        #expect(page.items.map(\.slug) == ["water", "everything"])
        #expect(page.items.map { $0.timer?.steps.map(\.key) } == [nil, ["pour", "drink"]])
    }

    // T2-M3: the DTOs decode the server's appearance (appearance.md §1.1) into the domain.
    @Test func topicDTOsDecodeTheAppearance() throws {
        let topicBody = try #require(try Fixtures.api("getTopic").body)
        let detail = try #require(try Endpoints.getTopic.erased.decodeResponse(topicBody) as? Topic)
        #expect(detail.appearance == TopicAppearance(color: .teal, icon: .emoji("🧪"), tags: ["Health"]))
        let body = try #require(try Fixtures.api("listTopics.tag").body)
        let page = try #require(try Endpoints.listTopics.erased.decodeResponse(body) as? Page<TopicSummary>)
        #expect(page.items.map(\.slug) == ["everything"])
        #expect(page.items.first?.appearance.tags == ["Health"])
    }
    // end T2-M3

    /// Keys that are required in `openapi.json` but that clients read as plain optionals, on
    /// purpose: the v2 ids and lap types of a stored timing are absent on a pre-v2 one
    /// (timers2.md §3.3: "iOS decodes all four as plain optionals"), a pause's v5 provenance
    /// `start_id`/`end_id` is absent on a pre-v5 one (lap-move.md §3.5: "decoded as plain
    /// optionals, not `@RequiredKey`"), and a `Timer`'s v2 lists default to `[]` for the v1 shape
    /// (§1.4). A `RunState`'s own fields stay required, and so does `RunEventOut.to`. A feedback
    /// item's `source_data` is the source's own document, free-form: its keys aren't
    /// (feedback.md §12.1).
    static func optionalOnTheWire(_ path: String) -> Bool {
        let patterns = [
            #"/segments/\d+/(lap_type|event_id|opened_by)$"#, #"/pauses/\d+/(id|start_id|end_id)$"#,
            #"/timing/terminal_id$"#,
            #"/timer/(laps|variables)$"#, #"/timer/(steps|laps)/\d+/alerts$"#, #"/source_data/.+"#,
        ]
        return (patterns + level4Keys).contains { path.range(of: $0, options: .regularExpression) != nil }
    }

    /// The response keys API level 4 added (run-epic.md §1.1). The app ships before the server
    /// (§1.9), so a level-3 server's response, which has none of them, must still decode: each
    /// reads as its default (false, 0, none, null).
    static let level4Keys = [
        #"/excluded$"#, #"/events/\d+/(lap_type|label|kind|gap|auto)$"#, #"/open/(event_id|opened_by)$"#,
        #"/state/(marks|last_activity_at)$"#, #"/timing/(marks|auto_ended)$"#,
        #"/timer/(auto_end_ms|run_noun)$"#, #"/timer/laps/\d+/target_ms$"#,
        #"/lap_types/\d+/(target_ms|runs_met)$"#, #"/series/\d+/(counted_ms|cycles)$"#, #"/excluded_runs$"#,
    ]

    /// `value` as a level-3 server would have sent it: every level-4 key removed.
    static func asLevel3(_ value: Any, path: String = "") -> Any {
        if let object = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, child) in object {
                let childPath = "\(path)/\(key)"
                if level4Keys.contains(where: { childPath.range(of: $0, options: .regularExpression) != nil }) {
                    continue
                }
                out[key] = freeFormMaps.contains(key) ? child : asLevel3(child, path: childPath)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.enumerated().map { asLevel3($1, path: "\(path)/\($0)") }
        }
        return value
    }

    /// F1 of the review of https://github.com/Richard-Lynch/quickr/pull/472: every success fixture
    /// (entries, runs, topics, stats, the feed), stripped to what a level-3 server sends, decodes.
    @Test(arguments: try Fixtures.apiNames().filter { $0 != "health" })
    func level3ResponseDecodes(name: String) throws {
        let fixture = try Fixtures.api(name)
        guard fixture.isSuccess, let body = fixture.body else { return }
        let endpoint = try #require(Endpoints.named(fixture.operationId))
        let root = try JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)
        let data = try JSONSerialization.data(withJSONObject: Self.asLevel3(root), options: .fragmentsAllowed)
        #expect(throws: Never.self, "\(name) as a level-3 server sends it") {
            _ = try endpoint.decodeResponse(data)
        }
    }

    @Test func level3DefaultsAreTheDocumentedOnes() throws {
        func level3(_ name: String) throws -> Data {
            let body = try #require(try Fixtures.api(name).body)
            let root = try JSONSerialization.jsonObject(with: body)
            return try JSONSerialization.data(withJSONObject: Self.asLevel3(root))
        }
        let entry = try #require(try Endpoints.getEntry.erased.decodeResponse(level3("getEntry.v1_timing")) as? Entry)
        #expect(!entry.excluded)
        #expect(entry.timing?.marks == [])
        #expect(entry.timing?.autoEnded == false)
        #expect(entry.timing?.segments.allSatisfy { !$0.excluded } == true)
        let run = try #require(try Endpoints.getRun.erased.decodeResponse(level3("getRun")) as? Run)
        #expect(run.state.marks == [])
        #expect(run.state.lastActivityAt == nil)
        #expect(run.events.allSatisfy { $0.event.lapType == nil && $0.event.gap == nil && $0.event.auto == nil })
        let topic = try #require(try Endpoints.getTopic.erased.decodeResponse(level3("getTopic")) as? Topic)
        #expect(topic.timer != nil)
        #expect(topic.timer?.autoEndMs == nil)
        #expect(topic.timer?.runNoun == nil)
        let lap = try JSONDecoder().decode(
            TopicTimerDTO.LapTypeDTO.self, from: Data(#"{"key": "run", "label": "Run", "alerts": []}"#.utf8))
        #expect(lap.targetMs == nil)
        let stats = try JSONDecoder().decode(TopicTimingDTO.self, from: level3("getTopicTiming.lap_types"))
        #expect(stats.excludedRuns == 0)
        #expect(stats.lapTypes.allSatisfy { $0.targetMs == nil && $0.runsMet == 0 })
        #expect(stats.series.allSatisfy { !$0.excluded && $0.cycles == 0 && $0.counted == $0.activeMs })
    }

    @Test func theOptionalKeysAreOnlyTheListedOnes() {
        #expect(Self.optionalOnTheWire("/entry/timing/terminal_id"))
        #expect(Self.optionalOnTheWire("/run/state/segments/1/event_id"))
        #expect(Self.optionalOnTheWire("/run/state/pauses/0/id"))
        #expect(Self.optionalOnTheWire("/run/state/pauses/0/start_id"))
        #expect(Self.optionalOnTheWire("/entry/timing/pauses/1/end_id"))
        #expect(!Self.optionalOnTheWire("/run/events/3/to"))
        #expect(!Self.optionalOnTheWire("/run/state/terminal_id"))
        #expect(!Self.optionalOnTheWire("/run/state/lap_count"))
        #expect(!Self.optionalOnTheWire("/run/state/next_lap_type"))
        #expect(!Self.optionalOnTheWire("/run/state/open/lap_type"))
        #expect(!Self.optionalOnTheWire("/run/state/segments/1/label"))
        #expect(Self.optionalOnTheWire("/source_data/resource/attributes/comment"))
        #expect(Self.optionalOnTheWire("/items/0/source_data/included"))
        #expect(!Self.optionalOnTheWire("/source_data"))
        #expect(!Self.optionalOnTheWire("/items/0/source_data"))
    }

    private static let freeFormMaps: Set<String> = ["meta", "option_counts", "json_schema", "effects"]

    /// Every copy of `value` with exactly one object key removed, with the removed key's path.
    static func withOneKeyRemoved(_ value: Any, path: String) -> [(String, Any)] {
        if let object = value as? [String: Any] {
            var variants: [(String, Any)] = []
            for (key, child) in object.sorted(by: { $0.key < $1.key }) {
                var removed = object
                removed[key] = nil
                variants.append(("\(path)/\(key)", removed))
                // A series point's `steps` and `lap_types` are maps; a topic's `steps` and a
                // timing's `lap_types` are arrays of objects.
                guard !freeFormMaps.contains(key), !(["steps", "lap_types"].contains(key) && child is [String: Any])
                else { continue }
                for (childPath, childVariant) in withOneKeyRemoved(child, path: "\(path)/\(key)") {
                    var copy = object
                    copy[key] = childVariant
                    variants.append((childPath, copy))
                }
            }
            return variants
        }
        if let array = value as? [Any] {
            return array.enumerated().flatMap { index, element in
                withOneKeyRemoved(element, path: "\(path)/\(index)").map { childPath, childVariant in
                    var copy = array
                    copy[index] = childVariant
                    return (childPath, copy as Any)
                }
            }
        }
        return []
    }

    @Test func everyJSONEndpointHasASuccessFixture() throws {
        let fixtures = try Fixtures.allAPI()
        for endpoint in Endpoints.all where endpoint.hasJSONResponse {
            #expect(
                fixtures.contains { $0.operationId == endpoint.operationId && $0.isSuccess },
                "no success fixture for \(endpoint.operationId)")
        }
    }

    /// The table matches `openapi.json`: same operations, methods and paths.
    @Test func endpointTableMatchesOpenAPI() throws {
        let url = Fixtures.root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("openapi.json")
        let spec = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let paths = try #require(spec["paths"] as? [String: [String: Any]])
        var operations: [String: (String, String)] = [:]
        for (path, methods) in paths {
            for (method, operation) in methods {
                guard let id = (operation as? [String: Any])?["operationId"] as? String else { continue }
                operations[id] = (method.uppercased(), path)
            }
        }
        #expect(Set(operations.keys) == Set(Endpoints.all.map(\.operationId)))
        for endpoint in Endpoints.all {
            guard let (method, path) = operations[endpoint.operationId] else { continue }
            #expect(endpoint.method.rawValue == method, "\(endpoint.operationId)")
            #expect(endpoint.pathTemplate == path, "\(endpoint.operationId)")
        }
    }

    @Test func mutationsAreTheNonGetOperationsExceptCheck() {
        for endpoint in Endpoints.all {
            #expect(endpoint.isMutation == (endpoint.method != .get && endpoint.operationId != "checkTopicVersion"))
        }
    }

    @Test func pathsArePercentEncoded() {
        #expect(Endpoints.getTopic.path(["ref": "a b/c"]) == "/api/v1/topics/a%20b%2Fc")
        #expect(
            Endpoints.getQuestionSeries.path(["ref": "sleep", "key": "hours"])
                == "/api/v1/topics/sleep/questions/hours/series")
    }

    private func matches(_ path: String, template: String) -> Bool {
        let pathParts = path.split(separator: "/", omittingEmptySubsequences: false)
        let templateParts = template.split(separator: "/", omittingEmptySubsequences: false)
        guard pathParts.count == templateParts.count else { return false }
        return zip(pathParts, templateParts).allSatisfy { part, pattern in
            if pattern.hasPrefix("{") { return !part.isEmpty }
            if pattern.contains("{") {  // `{ref}`-less suffixes like `entries.csv` never mix
                return false
            }
            return part == pattern
        }
    }
}

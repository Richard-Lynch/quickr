import Foundation
import QuickrCore
import QuickrTestSupport
import Testing

@testable import QuickrData

/// B5 request goldens (PLAN §2 "API client"): what the Swift client puts on the wire for every
/// mutating or request-bodied operation, in `shared/fixtures/requests/<operationId>[.<variant>].json`.
/// `backend/tests/test_request_goldens.py` validates each body against the Pydantic request
/// models and replays it through the app.
///
/// Each golden is built by the real `APIClient` (headers, path, query, `WireCoding` body) and
/// captured from a `FakeTransport`. With `QUICKR_UPDATE_VECTORS=1` the files are rewritten (stale
/// ones removed); otherwise they must match. `X-QuickR-Client` is the fixed placeholder
/// (client-versions.md §6), so a level bump or a new build number doesn't change them;
/// `APIClientTests` checks the real header.
@Suite(.timeLimit(.minutes(5))) struct RequestGoldenTests {
    /// Placeholders the pytest replay swaps for real values.
    static let identity = ServerIdentity(
        serverId: "11111111-1111-4111-8111-111111111111", epoch: "22222222-2222-4222-8222-222222222222")
    static let topicId = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
    static let entryIds = (1...3).map { UUID(uuidString: String(format: "44444444-4444-4444-8444-%012d", $0))! }
    static let apnsToken = "7c5d0e1fa2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d"
    /// A Live Activity push token: longer than a device token (timers.md §10.3).
    static let liveActivityToken = String(repeating: "a1b2c3d4e5f60718", count: 10)
    static let pushEndpoint = "https://web.push.apple.com/QGuQyavXutnMlB5k"
    /// The run of the timed v2 topic; its start event has the run's id (timers.md §3.2).
    static let runId = UUID(uuidString: "55555555-5555-4555-8555-000000000001")!
    static let eventIds = (1...17).map { String(format: "66666666-6666-4666-8666-%012d", $0) }
    static let device = RunEventInDTO.Device(apnsToken: apnsToken, liveActivity: false)
    /// A feedback row the pytest replay inserts (feedback.md §12.4).
    static let feedbackId = UUID(uuidString: "00000000-0000-4000-8000-0000000000f1")!

    static let directory = Fixtures.root.appendingPathComponent("requests", isDirectory: true)

    struct Case: Sendable, CustomStringConvertible {
        var name: String
        var origin: OutboxOrigin = .app
        var call: @Sendable (APIClient) async throws -> Void

        var description: String { name }
        var operationId: String { String(name.prefix { $0 != "." }) }
    }

    static let everything: [Question] = [
        Question(key: "glasses", label: "Glasses of water", kind: .int(.init(min: 0, max: 30, unit: "glasses"))),
        Question(
            key: "hours", label: "Hours slept", helpText: "Time actually asleep.",
            kind: .double(.init(min: 0, max: 24, decimals: 1, unit: "h"))),
        Question(
            key: "mood", label: "Mood",
            kind: .choice(
                .init(options: [
                    EnumOption(value: "great", label: "Great"), EnumOption(value: "ok", label: "OK"),
                    EnumOption(value: "poor", label: "Poor"),
                ]))),
        Question(
            key: "factors", label: "Factors", required: false,
            kind: .choice(
                .init(
                    options: [
                        EnumOption(value: "caffeine", label: "Caffeine"),
                        EnumOption(value: "screens", label: "Screens"),
                        EnumOption(value: "exercise", label: "Exercise"),
                    ], multiple: true, minSelected: 1, maxSelected: 2))),
        Question(key: "note", label: "Note", required: false, kind: .string(.init(maxLength: 280, multiline: true))),
    ]

    /// v2: the "poor" mood option is retired.
    static var everythingV2: [Question] {
        var questions = everything
        if case .choice(var rules) = questions[2].kind {
            rules.options[2].archived = true
            questions[2].kind = .choice(rules)
        }
        return questions
    }

    static let daily = Schedule.daily(
        .init(times: [TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 21, minute: 30)], timezone: "Europe/London"))

    static func date(_ text: String) -> Date { WireDate.parse(text)! }

    /// A run event's `at`: `RunInstant.format` of a whole millisecond (timers.md §2.3).
    static func at(_ text: String) -> String { RunInstant.format(RunInstant.parse(text)!) }

    /// A finish's answers, as `EntryCreateDTO` maps them.
    static func wire(_ answers: [String: AnswerValue]) -> [String: WireAnswer?] { answers.mapValues { WireAnswer($0) } }

    /// One tap of the run, as the `run.event` outbox kind sends it (timers.md §8.1): every
    /// event from iOS carries `device` (§10.3).
    static func runEvent(_ name: String, _ body: RunEventInDTO) -> Case {
        Case(name: "recordRunEvent." + name) { client in
            var body = body
            body.device = device
            _ = try await client.recordRunEvent(runId: runId, body)
        }
    }

    static let cases: [Case] = [
        // Topics
        Case(name: "createTopic") { client in
            _ = try await client.createTopic(
                TopicCreateDTO(
                    name: "Everything", description: "One of each question type.", questions: everything,
                    schedule: daily))
        },
        Case(name: "createTopic.interval") { client in
            _ = try await client.createTopic(
                TopicCreateDTO(
                    name: "Water", slug: "water",
                    questions: [Question(key: "glasses", label: "Glasses", kind: .int(.init(min: 0, max: 20)))],
                    schedule: .interval(.init(everyMinutes: 180, timezone: "Europe/London", notify: false))))
        },
        Case(name: "updateTopic") { client in
            _ = try await client.updateTopic(
                ref: topicId.wireString,
                TopicUpdateDTO(name: "Everything else", description: "Renamed.", expectedRevision: 1))
        },
        Case(name: "updateTopic.schedule_set") { client in
            _ = try await client.updateTopic(
                ref: topicId.wireString,
                TopicUpdateDTO(
                    schedule: .value(ScheduleInputDTO(.interval(.init(everyMinutes: 90, timezone: "UTC")))),
                    expectedRevision: 1))
        },
        Case(name: "updateTopic.schedule_cleared") { client in
            _ = try await client.updateTopic(ref: topicId.wireString, TopicUpdateDTO(schedule: .null))
        },
        // T2-M3: the Details save with the appearance (appearance.md §1.1, §7): one PATCH with
        // `expected_revision`; `null` and `[]` clear, an omitted field is unchanged.
        Case(name: "updateTopic.appearance") { client in
            let change = TopicDetailsChange(
                name: "Everything themed", appearance: AppearanceUpdate(color: .some(.teal), icon: .some(nil), tags: [])
            )
            _ = try await client.updateTopic(
                ref: topicId.wireString, TopicRequests.details(change, expectedRevision: 1))
        },
        Case(name: "createTopic.appearance") { client in
            _ = try await client.createTopic(
                TopicCreateDTO(
                    name: "Smoking", slug: "smoking",
                    questions: [Question(key: "count", label: "Count", kind: .int(.init(min: 0, max: 40)))],
                    appearance: TopicAppearance(color: .amber, icon: .emoji("🚬"), tags: ["Habit", "Health"])))
        },
        // end T2-M3
        Case(name: "archiveTopic") { client in
            _ = try await client.archiveTopic(ref: topicId.wireString, expectedRevision: 1)
        },
        Case(name: "unarchiveTopic") { client in
            _ = try await client.unarchiveTopic(ref: topicId.wireString, expectedRevision: 2)
        },
        Case(name: "deleteTopic") { client in
            _ = try await client.deleteTopic(ref: topicId.wireString)
        },
        // Versions
        Case(name: "publishTopicVersion") { client in
            _ = try await client.publishTopicVersion(
                ref: topicId.wireString,
                VersionCreateDTO(
                    questions: everythingV2, baseVersion: 1,
                    timer: TopicTimer(steps: [.init(key: "pour", label: "Pour"), .init(key: "drink", label: "Drink")]),
                    changeNote: "Retire 'poor'"))
        },
        // Timer v2 (timers2.md §1.1): a step with an alert, two lap types (one with an alert) and the
        // variables the alerts read. `at_ms` is output only, so a draft never sends it.
        Case(name: "publishTopicVersion.timer_v2") { client in
            _ = try await client.publishTopicVersion(
                ref: topicId.wireString,
                VersionCreateDTO(
                    questions: everything, baseVersion: 1,
                    timer: TopicTimer(
                        steps: [
                            .init(
                                key: "warmup", label: "Warm up",
                                alerts: [.init(key: "ready", label: "Ready", at: "warm - 30s")])
                        ],
                        laps: [
                            .init(key: "run", label: "Run", alerts: [.init(key: "turn", label: "Turn", at: "t / 2")]),
                            .init(key: "rest", label: "Rest"),
                        ],
                        variables: [.init(name: "warm", ms: 300_000), .init(name: "t", ms: 90_000)]),
                    changeNote: "Intervals"))
        },
        Case(name: "checkTopicVersion") { client in
            _ = try await client.checkTopicVersion(
                ref: topicId.wireString,
                VersionDraftDTO(questions: Array(everythingV2.prefix(3)), baseVersion: 1, timer: nil))
        },
        // Entries: the outbox's shapes (outbox.md §1)
        Case(name: "createEntry") { client in
            _ = try await client.createEntry(
                ref: topicId.wireString,
                EntryCreateDTO(
                    id: entryIds[0],
                    answers: [
                        "glasses": .int(6), "hours": .double(7.5), "mood": .string("great"),
                        "factors": .strings(["caffeine", "exercise"]), "note": .string("Slept well. \"Really\" 😴"),
                    ],
                    source: nil, capturedAt: date("2026-03-01T08:05:00.25Z"), notes: "Weekend.",
                    meta: ["device": "iphone"], version: 1))
        },
        Case(name: "createEntry.widget", origin: .widget) { client in
            _ = try await client.createEntry(
                ref: topicId.wireString,
                EntryCreateDTO(
                    id: entryIds[1], answers: ["glasses": .int(3), "hours": .double(6), "mood": .string("ok")],
                    source: nil, capturedAt: date("2026-03-02T07:55:00+01:00"), version: 1))
        },
        Case(name: "createEntry.notification", origin: .notification) { client in
            _ = try await client.createEntry(
                ref: topicId.wireString,
                EntryCreateDTO(
                    id: entryIds[2], answers: ["glasses": .int(1), "hours": .double(8.25), "mood": .string("poor")],
                    source: nil, capturedAt: date("2026-03-03T21:30:00Z"), version: 1))
        },
        Case(name: "updateEntry") { client in
            _ = try await client.updateEntry(
                id: entryIds[0],
                EntryUpdateDTO(
                    answers: ["glasses": .int(7), "note": nil, "factors": .strings(["screens"])], notes: "Edited.",
                    expectedRevision: 1))
        },
        Case(name: "updateEntry.captured_at") { client in
            _ = try await client.updateEntry(
                id: entryIds[0],
                EntryUpdateDTO(capturedAt: date("2026-03-01T09:00:00.000001Z"), meta: [:], expectedRevision: 1))
        },
        // Edit times on the finished run's entry (its id is the run's, timers.md §3.8): the first
        // step ends earlier; the lap, the skip and the pause are kept to the millisecond.
        Case(name: "updateEntry.timing") { client in
            let edit = TimingDraft.Edit(
                startedAt: RunInstant.parse("2026-03-05T08:00:00Z")!,
                segments: [
                    .init(kind: .step, step: "pour", endedAt: RunInstant.parse("2026-03-05T08:01:00Z")!),
                    .init(kind: .lap, step: nil, endedAt: RunInstant.parse("2026-03-05T08:03:00.75Z")!),
                    .init(kind: .lap, step: nil, endedAt: RunInstant.parse("2026-03-05T08:06:00Z")!),
                ],
                skipped: ["drink"],
                pauses: [
                    RunPause(
                        start: RunInstant.parse("2026-03-05T08:04:00Z")!,
                        end: RunInstant.parse("2026-03-05T08:05:15.125Z")!)
                ])
            _ = try await client.updateEntry(
                id: runId, EntryUpdateDTO(timing: TimingEditDTO(edit), expectedRevision: 1))
        },
        // run-epic.md §1.4: the entry is bad data; nothing else is sent.
        Case(name: "updateEntry.excluded") { client in
            _ = try await client.updateEntry(id: entryIds[0], EntryUpdateDTO(excluded: true))
        },
        Case(name: "deleteEntry") { client in
            _ = try await client.deleteEntry(id: entryIds[0])
        },
        // Runs: one tap of each type on the v2 timer (steps pour, drink), in the order the
        // replay builds them: start, next to drink, skip drink, lap, pause, resume, stop (no
        // answers: the run is finishing), finish. The discard throws away a just-started run.
        runEvent(
            "start",
            RunEventInDTO(
                id: runId.wireString, type: "start", at: at("2026-03-05T08:00:00Z"), topicId: topicId.wireString,
                version: 2)),
        runEvent("next", RunEventInDTO(id: eventIds[0], type: "next", at: at("2026-03-05T08:01:30.25Z"), seg: 0)),
        runEvent(
            "skip",
            RunEventInDTO(id: eventIds[1], type: "skip", at: at("2026-03-05T08:02:10.5Z"), seg: 1, step: "drink")),
        runEvent("lap", RunEventInDTO(id: eventIds[2], type: "lap", at: at("2026-03-05T08:03:00.75Z"), seg: 1)),
        runEvent("pause", RunEventInDTO(id: eventIds[3], type: "pause", at: at("2026-03-05T08:04:00Z"))),
        runEvent(
            "resume",
            RunEventInDTO(id: eventIds[4], type: "resume", at: at("2026-03-05T08:05:15.125Z"), pauseId: eventIds[3])),
        runEvent("stop", RunEventInDTO(id: eventIds[5], type: "stop", at: at("2026-03-05T08:06:00Z"))),
        runEvent(
            "finish",
            RunEventInDTO(
                id: eventIds[6], type: "finish", at: at("2026-03-05T08:07:20Z"),
                answers: wire(["glasses": .int(2), "hours": .double(7.5), "mood": .string("ok")]),
                notes: "Two glasses.")),
        runEvent("discard", RunEventInDTO(id: eventIds[7], type: "discard", at: at("2026-03-05T08:08:00Z"))),
        // timers2.md §4: on the finished run, a reopen of its stop (the terminal, `timing.terminal_id`)
        // and a remove of its pause (`TimingPause.id`), each replayed on its own.
        runEvent(
            "reopen",
            RunEventInDTO(id: eventIds[8], type: "reopen", at: at("2026-03-05T08:09:00Z"), target: eventIds[5])),
        runEvent(
            "remove",
            RunEventInDTO(id: eventIds[9], type: "remove", at: at("2026-03-05T08:09:30.5Z"), target: eventIds[3])),
        // lap-move.md §3.2: on the finished run, a move of its lap 10 s earlier (a late merge).
        runEvent(
            "move",
            RunEventInDTO(
                id: eventIds[10], type: "move", at: at("2026-03-05T08:09:45Z"), target: eventIds[2],
                to: at("2026-03-05T08:02:50.75Z"))),
        // Fold v6 (run-epic.md §1.2 to §1.6). A lap that names its type, on a run of the version
        // `publishTopicVersion.timer_v2` publishes (lap types run, rest); a mark on the open run;
        // and on the finished run: its lap flagged as bad data, its start and its stop moved, and
        // Carry on (a reopen whose gap stays active time). The automatic stop is the server's own:
        // no client sends one.
        runEvent(
            "lap_typed",
            RunEventInDTO(id: eventIds[11], type: "lap", at: at("2026-03-05T08:01:00Z"), seg: 0, lapType: "rest")),
        runEvent(
            "mark",
            RunEventInDTO(id: eventIds[12], type: "mark", at: at("2026-03-05T08:01:40.5Z"), label: "cough")),
        runEvent(
            "exclude",
            RunEventInDTO(
                id: eventIds[13], type: "exclude", at: at("2026-03-05T08:10:00Z"), target: eventIds[2], excluded: true)),
        runEvent(
            "move_start",
            RunEventInDTO(
                id: eventIds[14], type: "move", at: at("2026-03-05T08:10:10Z"), target: runId.wireString,
                to: at("2026-03-05T07:59:30Z"))),
        runEvent(
            "move_stop",
            RunEventInDTO(
                id: eventIds[15], type: "move", at: at("2026-03-05T08:10:20Z"), target: eventIds[5],
                to: at("2026-03-05T08:06:30Z"))),
        runEvent(
            "reopen_active",
            RunEventInDTO(
                id: eventIds[16], type: "reopen", at: at("2026-03-05T08:10:30Z"), target: eventIds[5], gap: "active")),
        // Push
        Case(name: "createPushSubscription") { client in
            let json =
                #"{"endpoint": "\#(pushEndpoint)", "keys": {"p256dh": "BOr8uW3hZ8t3Qn0dJ4Xq-key", "auth": "x5sQe1Zl0dAuth"}, "user_agent": "quickR iOS"}"#
            let body = try WireCoding.decoder().decode(PushSubscriptionInDTO.self, from: Data(json.utf8))
            _ = try await client.createPushSubscription(body)
        },
        Case(name: "deletePushSubscription") { client in
            let body = try WireCoding.decoder().decode(
                PushSubscriptionDeleteDTO.self, from: Data(#"{"endpoint": "\#(pushEndpoint)"}"#.utf8))
            _ = try await client.deletePushSubscription(body)
        },
        Case(name: "sendTestPush") { client in
            _ = try await client.sendTestPush()
        },
        Case(name: "registerApnsDevice") { client in
            _ = try await client.registerApnsDevice(
                ApnsDeviceInDTO(
                    token: apnsToken, environment: .sandbox, bundleId: "com.bahumia.quickr", appVersion: "1.0 (1)",
                    deviceName: "iPhone"))
        },
        Case(name: "deleteApnsDevice") { client in
            _ = try await client.deleteApnsDevice(ApnsDeviceRefDTO(token: apnsToken))
        },
        Case(name: "sendApnsTestPush") { client in
            _ = try await client.sendApnsTestPush(ApnsDeviceRefDTO(token: apnsToken))
        },
        // Live Activity tokens, as `LiveActivityTokens` registers them: the device's push-to-start
        // token, and an activity's update token for the open run (its server id, lowercase).
        Case(name: "registerLiveActivity.start") { client in
            _ = try await client.registerLiveActivity(
                LiveActivityInDTO(token: liveActivityToken, kind: .start, deviceToken: apnsToken, environment: .sandbox)
            )
        },
        Case(name: "registerLiveActivity.update") { client in
            _ = try await client.registerLiveActivity(
                LiveActivityInDTO(
                    token: liveActivityToken, kind: .update, deviceToken: apnsToken, environment: .sandbox,
                    topicId: topicId.wireString, runId: runId.wireString))
        },
        Case(name: "deleteLiveActivity") { client in
            _ = try await client.deleteLiveActivity(LiveActivityRefDTO(token: liveActivityToken))
        },
        // Feedback: the detail screen's status change, one PATCH `{status}` (feedback.md §12.3).
        Case(name: "updateFeedback") { client in
            _ = try await client.updateFeedback(id: feedbackId, FeedbackUpdateDTO(status: .triaged))
        },
    ]

    /// The golden file for one case: `{operation_id, request: {method, path, headers, body}}`.
    static func render(_ testCase: Case) async throws -> String {
        let transport = FakeTransport()
        transport.enqueue(.failure(.unreachable("golden capture")))
        let client = APIClient(
            baseURL: URL(string: "https://quickr.test")!, transport: transport,
            identity: StaticServerIdentity(identity), origin: testCase.origin, clientHeader: ClientHeader.placeholder)
        try await testCase.call(client)
        let request = try #require(transport.requests.only)
        let target =
            request.url.path(percentEncoded: true) + (request.url.query(percentEncoded: true).map { "?" + $0 } ?? "")
        let body: Any = try request.body.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()
        let golden: [String: Any] = [
            "operation_id": testCase.operationId,
            "request": [
                "method": request.method.rawValue, "path": target, "headers": request.headers.all, "body": body,
            ] as [String: Any],
        ]
        return CanonicalJSON.render(golden)
    }

    @Test func goldensMatchCommitted() async throws {
        var rendered: [String: String] = [:]
        for testCase in Self.cases {
            #expect(rendered.updateValue(try await Self.render(testCase), forKey: testCase.name + ".json") == nil)
        }
        let updating = ProcessInfo.processInfo.environment["QUICKR_UPDATE_VECTORS"] == "1"
        let manager = FileManager.default
        let existing = Set((try? manager.contentsOfDirectory(atPath: Self.directory.path)) ?? [])
            .filter { $0.hasSuffix(".json") }
        if updating {
            try manager.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            for stale in existing.subtracting(rendered.keys) {
                try manager.removeItem(at: Self.directory.appendingPathComponent(stale))
            }
            for (name, content) in rendered {
                try Data(content.utf8).write(to: Self.directory.appendingPathComponent(name))
            }
            return
        }
        let stale = "shared/fixtures/requests is stale - run QUICKR_UPDATE_VECTORS=1 swift test --filter RequestGolden"
        #expect(existing == Set(rendered.keys), "\(stale)")
        for (name, content) in rendered.sorted(by: { $0.key < $1.key }) {
            let committed = try? String(contentsOf: Self.directory.appendingPathComponent(name), encoding: .utf8)
            #expect(committed == content, "\(name): \(stale)")
        }
    }

    /// G1 for requests (PLAN §6a rule 12): every mutation and every operation with a body has at
    /// least one golden, and every golden names a known operation.
    /// Operations the app doesn't send yet; each one gets its goldens with the WP that sends it.
    /// The backend's `test_request_goldens.py` lists the same ones.
    static let noGoldenYet: Set<String> = []

    @Test func everyMutationAndBodiedOperationHasAGolden() {
        let covered = Set(Self.cases.map(\.operationId))
        for endpoint in Endpoints.all where endpoint.isMutation || endpoint.hasRequestBody {
            guard !Self.noGoldenYet.contains(endpoint.operationId) else { continue }
            #expect(covered.contains(endpoint.operationId), "no request golden for \(endpoint.operationId)")
        }
        #expect(covered.isDisjoint(with: Self.noGoldenYet), "a stale exclusion: the golden exists now")
        for operationId in covered {
            #expect(Endpoints.named(operationId) != nil, "unknown operation \(operationId)")
        }
    }

    /// Every golden body decodes back into its request DTO, and its path fits the endpoint.
    @Test(arguments: cases)
    func goldenRoundTrips(_ testCase: Case) async throws {
        let json = try await Self.render(testCase)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let request = try #require(object["request"] as? [String: Any])
        let endpoint = try #require(Endpoints.named(testCase.operationId))
        #expect(request["method"] as? String == endpoint.method.rawValue)
        let headers = try #require(request["headers"] as? [String: String])
        #expect(headers["x-quickr-channel"] == "ios")
        #expect((headers["x-quickr-expect-epoch"] != nil) == endpoint.isMutation)
        if let body = request["body"], !(body is NSNull) {
            #expect(endpoint.hasRequestBody)
            #expect(headers["content-type"] == "application/json")
            _ = try endpoint.decodeRequestBody(try JSONSerialization.data(withJSONObject: body))
        } else {
            #expect(!endpoint.hasRequestBody)
        }
    }

    @Test func canonicalJSONMatchesPythonDumps() throws {
        let data = Data(#"{"b": [1, 2.5, 3.0, true, null, {}], "a": "é\n\"", "c": []}"#.utf8)
        #expect(
            try CanonicalJSON.render(data: data)
                == "{\n  \"a\": \"é\\n\\\"\",\n  \"b\": [\n    1,\n    2.5,\n    3.0,\n    true,\n    null,\n    {}\n  ],\n  \"c\": []\n}\n"
        )
    }
}

extension Array {
    /// The single element, or nil.
    fileprivate var only: Element? { count == 1 ? first : nil }
}

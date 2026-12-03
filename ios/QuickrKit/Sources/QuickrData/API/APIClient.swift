import Foundation
import QuickrCore

/// The store's server identity: `sync_state.server_id` and `epoch` (sync-protocol.md §1.4).
public protocol ServerIdentityProvider: Sendable {
    /// Nil before the store has been bootstrapped. Mutations need one; reads without one skip the
    /// header comparison (bootstrap adopts the identity from the response).
    func currentIdentity() async throws -> ServerIdentity?
}

/// A Cloudflare Access service token (PLAN §2 "Headers").
public struct AccessCredentials: Sendable, Hashable {
    public var clientId: String
    public var clientSecret: String

    public init(clientId: String, clientSecret: String) {
        self.clientId = clientId
        self.clientSecret = clientSecret
    }
}

/// Where the Access headers come from (the shared Keychain in the app), per server. Nil when none
/// are configured for it, and then no Access headers are sent.
public protocol AccessCredentialsProvider: Sendable {
    /// The token for requests to `baseURL` (the request's target), so a request can only ever
    /// carry the token of the server it goes to.
    func accessCredentials(for baseURL: URL) async throws -> AccessCredentials?
}

/// A fixed identity, for tests and for callers that already hold one.
public struct StaticServerIdentity: ServerIdentityProvider {
    public var identity: ServerIdentity?

    public init(_ identity: ServerIdentity?) { self.identity = identity }

    public func currentIdentity() async throws -> ServerIdentity? { identity }
}

/// Fixed Access credentials (or none).
public struct StaticAccessCredentials: AccessCredentialsProvider {
    public var credentials: AccessCredentials?

    public init(_ credentials: AccessCredentials?) { self.credentials = credentials }

    public func accessCredentials(for baseURL: URL) async throws -> AccessCredentials? { credentials }
}

/// Where the run-event offset goes (timers.md §5.1 item 2): every response's
/// `X-QuickR-Server-Time`, errors included, as one sample. `StoreServerOffset` keeps it in the
/// store's `sync_state.server_offset_ms`.
public protocol ServerOffsetRecorder: Sendable {
    /// One qualifying sample: `server_time − (t_send + t_recv) / 2`, from a response whose round
    /// trip took at most 5 s. The latest one wins.
    func record(offsetMs: Int) async
}

/// Per-call options.
public struct RequestOptions: Sendable, Hashable {
    /// The identity a mutation must target, instead of the provider's current one. The outbox
    /// passes the claim's (`store.server_id`, `claim_epoch`; outbox.md §4). For a read it is the
    /// identity the response is checked against.
    public var expecting: ServerIdentity?
    /// Nil uses the operation's default: 30 s for feed pages, 15 s otherwise. The outbox caps it by
    /// the remaining budget.
    public var timeout: Duration?

    public init(expecting: ServerIdentity? = nil, timeout: Duration? = nil) {
        self.expecting = expecting
        self.timeout = timeout
    }
}

/// A request the client refused to send. Network and server failures are never thrown: they are
/// `APIOutcome`s.
public enum APIClientError: Error, Sendable, Hashable, CustomStringConvertible {
    /// A mutation without a server identity to expect: the store isn't bootstrapped.
    case noServerIdentity(operationId: String)
    case encodingFailed(operationId: String, reason: String)
    /// The identity or credentials provider threw.
    case providerFailed(String)

    public var description: String {
        switch self {
        case .noServerIdentity(let operationId): "\(operationId): no server identity to expect (store not bootstrapped)"
        case .encodingFailed(let operationId, let reason): "\(operationId): could not encode the body: \(reason)"
        case .providerFailed(let reason): "credentials or identity unavailable: \(reason)"
        }
    }
}

/// Entry filters shared by listEntries, exportEntriesCsv, getTopicStats, getTopicTiming and getQuestionSeries.
public struct EntryFilters: Sendable, Hashable {
    public var capturedFrom: Date?
    public var capturedTo: Date?
    public var version: Int?
    public var source: String?
    public var channel: Channel?

    public init(
        capturedFrom: Date? = nil, capturedTo: Date? = nil, version: Int? = nil, source: String? = nil,
        channel: Channel? = nil
    ) {
        self.capturedFrom = capturedFrom
        self.capturedTo = capturedTo
        self.version = version
        self.source = source
        self.channel = channel
    }

    var queryItems: [URLQueryItem] {
        [
            capturedFrom.map { URLQueryItem(name: "captured_from", value: WireDate.format($0)) },
            capturedTo.map { URLQueryItem(name: "captured_to", value: WireDate.format($0)) },
            version.map { URLQueryItem(name: "version", value: String($0)) },
            source.map { URLQueryItem(name: "source", value: $0) },
            channel.map { URLQueryItem(name: "channel", value: $0.rawValue) },
        ].compactMap { $0 }
    }
}

/// The typed quickR API client: one method per `operationId` (`Endpoints`), over a `Transport`.
///
/// Every request carries `Accept`, `Cache-Control: no-store`, `X-QuickR-Channel: ios`,
/// `X-QuickR-Client` (client-versions.md §3.1) and, when configured, the Access headers; a body
/// adds `Content-Type`. Every mutation also carries
/// `X-QuickR-Expect-Server-Id` and `X-QuickR-Expect-Epoch` (F10). Every response is checked against
/// the expected identity before it is interpreted, and classified into an `APIOutcome`.
///
/// While `levels` knows this build is below the server's minimum, nothing is sent but `health`
/// and `getClientVersions`: every other call answers `clientOutdated` at once (client-versions.md
/// §4.1).
///
/// `createEntry` fills a missing `source` from `origin`, the surface the client runs in.
public struct APIClient: Sendable {
    public static let defaultTimeout: Duration = .seconds(15)
    public static let feedTimeout: Duration = .seconds(30)
    /// A CSV export streams the whole topic: minutes are fine, 15 s is not.
    public static let exportTimeout: Duration = .seconds(120)
    public static let feedPageLimit = 500

    public var baseURL: URL
    public var transport: any Transport
    public var identity: any ServerIdentityProvider
    public var credentials: any AccessCredentialsProvider
    public var origin: OutboxOrigin
    /// Gets an offset sample from every response that carries `X-QuickR-Server-Time` (§5.1); nil
    /// keeps none.
    public var serverOffset: (any ServerOffsetRecorder)?
    /// The device clock, epoch milliseconds, read just before a request and just after its answer.
    public var deviceNow: @Sendable () -> Int
    /// The outdated state, asked before every request, and where every response's API levels go
    /// (client-versions.md §4.1); nil sends always and keeps nothing.
    public var levels: (any ClientLevelGate)?
    /// `X-QuickR-Client`: this build's, or the goldens' placeholder.
    public var clientHeader: String

    /// The calls an outdated build still makes: the server never refuses them (§3.3).
    static let sentWhileOutdated: Set<String> = [Endpoints.health.operationId, Endpoints.getClientVersions.operationId]

    public init(
        baseURL: URL, transport: any Transport, identity: any ServerIdentityProvider,
        credentials: any AccessCredentialsProvider = StaticAccessCredentials(nil), origin: OutboxOrigin = .app,
        serverOffset: (any ServerOffsetRecorder)? = nil, levels: (any ClientLevelGate)? = nil,
        clientHeader: String = ClientHeader.current,
        deviceNow: @escaping @Sendable () -> Int = { RunInstant.milliseconds(Date()) }
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.identity = identity
        self.credentials = credentials
        self.origin = origin
        self.serverOffset = serverOffset
        self.levels = levels
        self.clientHeader = clientHeader
        self.deviceNow = deviceNow
    }

    // MARK: Meta

    public func health(_ options: RequestOptions = .init()) async throws -> APIResponse<Health> {
        try await send(Endpoints.health, options: options)
    }

    public func listQuestionTypes(_ options: RequestOptions = .init()) async throws -> APIResponse<[QuestionTypeInfo]> {
        try await send(Endpoints.listQuestionTypes, options: options)
    }

    public func getLimits(_ options: RequestOptions = .init()) async throws -> APIResponse<Limits> {
        try await send(Endpoints.getLimits, options: options)
    }

    public func getClientVersions(_ options: RequestOptions = .init()) async throws -> APIResponse<ClientVersions> {
        try await send(Endpoints.getClientVersions, options: options)
    }

    // MARK: Topics

    /// `status` is `active`, `archived` or `all`; `sort` one of the server's `TopicSort` values.
    public func listTopics(
        status: String? = nil, query: String? = nil, sort: String? = nil, dueOnly: Bool? = nil, limit: Int? = nil,
        offset: Int? = nil, options: RequestOptions = .init()
    ) async throws -> APIResponse<Page<TopicSummary>> {
        let items: [URLQueryItem?] = [
            query.map { URLQueryItem(name: "q", value: $0) },
            status.map { URLQueryItem(name: "status", value: $0) },
            sort.map { URLQueryItem(name: "sort", value: $0) },
            dueOnly.map { URLQueryItem(name: "due_only", value: $0 ? "true" : "false") },
            limit.map { URLQueryItem(name: "limit", value: String($0)) },
            offset.map { URLQueryItem(name: "offset", value: String($0)) },
        ]
        return try await send(Endpoints.listTopics, query: items.compactMap { $0 }, options: options)
    }

    public func createTopic(_ body: TopicCreateDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<Topic>
    {
        try await send(Endpoints.createTopic, body: body, options: options)
    }

    /// `ref` is a topic id or slug.
    public func getTopic(ref: String, options: RequestOptions = .init()) async throws -> APIResponse<Topic> {
        try await send(Endpoints.getTopic, path: ["ref": ref], options: options)
    }

    public func updateTopic(ref: String, _ body: TopicUpdateDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<Topic>
    {
        try await send(Endpoints.updateTopic, path: ["ref": ref], body: body, options: options)
    }

    public func deleteTopic(ref: String, options: RequestOptions = .init()) async throws -> APIResponse<EmptyBody> {
        try await send(Endpoints.deleteTopic, path: ["ref": ref], options: options)
    }

    public func archiveTopic(ref: String, expectedRevision: Int? = nil, options: RequestOptions = .init())
        async throws -> APIResponse<Topic>
    {
        try await send(
            Endpoints.archiveTopic, path: ["ref": ref], query: Self.expectedRevision(expectedRevision),
            options: options)
    }

    public func unarchiveTopic(ref: String, expectedRevision: Int? = nil, options: RequestOptions = .init())
        async throws -> APIResponse<Topic>
    {
        try await send(
            Endpoints.unarchiveTopic, path: ["ref": ref], query: Self.expectedRevision(expectedRevision),
            options: options)
    }

    // MARK: Versions

    public func listTopicVersions(ref: String, options: RequestOptions = .init()) async throws
        -> APIResponse<[TopicVersion]>
    {
        try await send(Endpoints.listTopicVersions, path: ["ref": ref], options: options)
    }

    public func publishTopicVersion(ref: String, _ body: VersionCreateDTO, options: RequestOptions = .init())
        async throws -> APIResponse<Topic>
    {
        try await send(Endpoints.publishTopicVersion, path: ["ref": ref], body: body, options: options)
    }

    public func checkTopicVersion(ref: String, _ body: VersionDraftDTO, options: RequestOptions = .init())
        async throws -> APIResponse<CompatibilityReport>
    {
        try await send(Endpoints.checkTopicVersion, path: ["ref": ref], body: body, options: options)
    }

    // MARK: Entries

    /// `order` is one of the server's `EntryOrder` values (`-captured_at` by default).
    public func listEntries(
        ref: String, filters: EntryFilters = .init(), order: String? = nil, limit: Int? = nil, offset: Int? = nil,
        options: RequestOptions = .init()
    ) async throws -> APIResponse<Page<Entry>> {
        let items: [URLQueryItem?] = [
            order.map { URLQueryItem(name: "order", value: $0) },
            limit.map { URLQueryItem(name: "limit", value: String($0)) },
            offset.map { URLQueryItem(name: "offset", value: String($0)) },
        ]
        return try await send(
            Endpoints.listEntries, path: ["ref": ref], query: items.compactMap { $0 } + filters.queryItems,
            options: options)
    }

    /// `ref` is the topic id (the outbox never addresses a topic by slug). A nil `body.source`
    /// becomes the client's `origin.source`.
    public func createEntry(ref: String, _ body: EntryCreateDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<Entry>
    {
        var body = body
        if body.source == nil { body.source = origin.source }
        return try await send(Endpoints.createEntry, path: ["ref": ref], body: body, options: options)
    }

    /// The CSV bytes. A 2xx that isn't `text/csv` (a captive portal) is `uncertain`.
    public func exportEntriesCsv(ref: String, filters: EntryFilters = .init(), options: RequestOptions = .init())
        async throws -> APIResponse<Data>
    {
        try await send(Endpoints.exportEntriesCsv, path: ["ref": ref], query: filters.queryItems, options: options)
    }

    /// The CSV written to `destination` as it arrives (never held in memory), checked like any
    /// read: a 2xx from another server, or one that isn't `text/csv`, is not a success, and then
    /// nothing is left at `destination`. 120 s unless `options` says otherwise.
    public func downloadEntriesCsv(
        ref: String, filters: EntryFilters = .init(), to destination: URL, options: RequestOptions = .init()
    ) async throws -> APIResponse<URL> {
        var options = options
        options.timeout = options.timeout ?? Self.exportTimeout
        let expected = try await expectedIdentity(options)
        if let refused = await refusedWhileOutdated(Endpoints.exportEntriesCsv, expected: expected, as: URL.self) {
            return refused
        }
        let request = try await build(
            Endpoints.exportEntriesCsv, path: ["ref": ref], query: filters.queryItems, body: nil, options: options,
            expected: expected)
        let result: Result<HTTPResponse, TransportError>
        do {
            result = .success(try await transport.download(request, to: destination))
        } catch let error as TransportError {
            result = .failure(error)
        } catch {
            result = .failure(.failed(String(describing: error), requestStarted: true))
        }
        let response = APIClassifier.classify(result, expected: expected) { response in
            let type = response.headers["Content-Type"]?.lowercased() ?? ""
            guard type.hasPrefix("text/csv") else { throw ContractError.invalid("not text/csv: \(type)") }
            return destination
        }
        if case .success(let value) = result {
            await recordLevels(value, outcome: response.outcome, expected: expected)
        }
        if case .success = response.outcome {} else { try? FileManager.default.removeItem(at: destination) }
        return response
    }

    public func getEntry(id: UUID, options: RequestOptions = .init()) async throws -> APIResponse<Entry> {
        try await send(Endpoints.getEntry, path: ["entry_id": id.wireString], options: options)
    }

    public func updateEntry(id: UUID, _ body: EntryUpdateDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<Entry>
    {
        try await send(Endpoints.updateEntry, path: ["entry_id": id.wireString], body: body, options: options)
    }

    public func deleteEntry(id: UUID, options: RequestOptions = .init()) async throws -> APIResponse<EmptyBody> {
        try await send(Endpoints.deleteEntry, path: ["entry_id": id.wireString], options: options)
    }

    // MARK: Runs

    /// One tap on a run (timers.md §3.2). `runId` may be an alias. A nil `body.source` becomes
    /// the client's `origin.source`.
    public func recordRunEvent(runId: UUID, _ body: RunEventInDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<RunEventResult>
    {
        var body = body
        if body.source == nil { body.source = origin.source }
        return try await send(
            Endpoints.recordRunEvent, path: ["run_id": runId.wireString], body: body, options: options)
    }

    public func getRun(id: UUID, options: RequestOptions = .init()) async throws -> APIResponse<Run> {
        try await send(Endpoints.getRun, path: ["run_id": id.wireString], options: options)
    }

    /// `statuses`: `open` and/or `finishing` (the server's default is both).
    public func listRuns(statuses: [String] = [], topic: String? = nil, options: RequestOptions = .init())
        async throws -> APIResponse<[Run]>
    {
        var items = statuses.map { URLQueryItem(name: "status", value: $0) }
        if let topic { items.append(URLQueryItem(name: "topic", value: topic)) }
        return try await send(Endpoints.listRuns, query: items, options: options)
    }

    // MARK: Feed

    /// One feed page (sync-protocol.md §1.1): 30 s timeout unless `options` says otherwise.
    public func listChanges(after cursor: Int, limit: Int = feedPageLimit, options: RequestOptions = .init())
        async throws -> APIResponse<ChangePage>
    {
        var options = options
        options.timeout = options.timeout ?? Self.feedTimeout
        return try await send(
            Endpoints.listChanges,
            query: [
                URLQueryItem(name: "after", value: String(cursor)), URLQueryItem(name: "limit", value: String(limit)),
            ],
            options: options)
    }

    // MARK: Stats

    public func getTopicStats(ref: String, filters: EntryFilters = .init(), options: RequestOptions = .init())
        async throws -> APIResponse<TopicStats>
    {
        try await send(Endpoints.getTopicStats, path: ["ref": ref], query: filters.queryItems, options: options)
    }

    public func getTopicTiming(ref: String, filters: EntryFilters = .init(), options: RequestOptions = .init())
        async throws -> APIResponse<TopicTimingDTO>
    {
        try await send(Endpoints.getTopicTiming, path: ["ref": ref], query: filters.queryItems, options: options)
    }

    /// `timezone` is an IANA name for bucketing (the server defaults to UTC).
    public func getQuestionSeries(
        ref: String, key: String, bucket: QuestionSeries.Bucket? = nil, timezone: String? = nil,
        filters: EntryFilters = .init(), options: RequestOptions = .init()
    ) async throws -> APIResponse<QuestionSeries> {
        let items: [URLQueryItem?] = [
            bucket.map { URLQueryItem(name: "bucket", value: $0.rawValue) },
            timezone.map { URLQueryItem(name: "tz", value: $0) },
        ]
        return try await send(
            Endpoints.getQuestionSeries, path: ["ref": ref, "key": key],
            query: items.compactMap { $0 } + filters.queryItems, options: options)
    }

    // MARK: Push

    public func getPushConfig(_ options: RequestOptions = .init()) async throws -> APIResponse<PushConfig> {
        try await send(Endpoints.getPushConfig, options: options)
    }

    public func createPushSubscription(_ body: PushSubscriptionInDTO, options: RequestOptions = .init())
        async throws -> APIResponse<PushSubscription>
    {
        try await send(Endpoints.createPushSubscription, body: body, options: options)
    }

    public func deletePushSubscription(_ body: PushSubscriptionDeleteDTO, options: RequestOptions = .init())
        async throws -> APIResponse<EmptyBody>
    {
        try await send(Endpoints.deletePushSubscription, body: body, options: options)
    }

    public func sendTestPush(_ options: RequestOptions = .init()) async throws -> APIResponse<PushTestResult> {
        try await send(Endpoints.sendTestPush, options: options)
    }

    public func registerApnsDevice(_ body: ApnsDeviceInDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<ApnsDevice>
    {
        try await send(Endpoints.registerApnsDevice, body: body, options: options)
    }

    public func deleteApnsDevice(_ body: ApnsDeviceRefDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<EmptyBody>
    {
        try await send(Endpoints.deleteApnsDevice, body: body, options: options)
    }

    public func sendApnsTestPush(_ body: ApnsDeviceRefDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<PushTestResult>
    {
        try await send(Endpoints.sendApnsTestPush, body: body, options: options)
    }

    /// A Live Activity push token: the device's push-to-start token, or one activity's (timers.md §10.3).
    public func registerLiveActivity(_ body: LiveActivityInDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<LiveActivityDTO>
    {
        try await send(Endpoints.registerLiveActivity, body: body, options: options)
    }

    public func deleteLiveActivity(_ body: LiveActivityRefDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<EmptyBody>
    {
        try await send(Endpoints.deleteLiveActivity, body: body, options: options)
    }

    // MARK: Feedback

    /// One page of feedback (every source unless `source`), newest first (feedback.md §9.1). `include`, `statuses`:
    /// one query item per value. Pass the previous page's `nextCursor` with the same filters.
    public func listFeedback(
        statuses: [FeedbackStatus] = [], source: FeedbackSource? = nil, kind: FeedbackKind? = nil,
        include: [FeedbackInclude] = [], cursor: String? = nil, limit: Int? = nil, options: RequestOptions = .init()
    ) async throws -> APIResponse<FeedbackPage> {
        let items: [URLQueryItem?] = [
            source.map { URLQueryItem(name: "source", value: $0.rawValue) },
            kind.map { URLQueryItem(name: "kind", value: $0.rawValue) },
            cursor.map { URLQueryItem(name: "cursor", value: $0) },
            limit.map { URLQueryItem(name: "limit", value: String($0)) },
        ]
        return try await send(
            Endpoints.listFeedback,
            query: Self.feedbackInclude(include) + statuses.map { URLQueryItem(name: "status", value: $0.rawValue) }
                + items.compactMap { $0 },
            options: options)
    }

    public func getFeedback(id: UUID, include: [FeedbackInclude] = [], options: RequestOptions = .init())
        async throws -> APIResponse<Feedback>
    {
        try await send(
            Endpoints.getFeedback, path: ["feedback_id": id.wireString], query: Self.feedbackInclude(include),
            options: options)
    }

    /// Triage: only the fields set in `body` change. Answers the basics and `triage`.
    public func updateFeedback(id: UUID, _ body: FeedbackUpdateDTO, options: RequestOptions = .init()) async throws
        -> APIResponse<Feedback>
    {
        try await send(Endpoints.updateFeedback, path: ["feedback_id": id.wireString], body: body, options: options)
    }

    /// A screenshot's bytes, with the Access headers (an `AsyncImage` would send none). A 2xx
    /// that isn't `image/*` (a captive portal) is `uncertain`.
    public func feedbackScreenshot(id: UUID, index: Int, options: RequestOptions = .init()) async throws
        -> APIResponse<Data>
    {
        try await send(
            Endpoints.getFeedbackScreenshot, path: ["feedback_id": id.wireString, "index": String(index)],
            options: options)
    }

    private static func feedbackInclude(_ include: [FeedbackInclude]) -> [URLQueryItem] {
        include.map { URLQueryItem(name: "include", value: $0.rawValue) }
    }

    // MARK: Core

    /// Builds, sends and classifies one call. Throws only `APIClientError`.
    public func send<Body, Response>(
        _ endpoint: Endpoint<Body, Response>, path parameters: [String: String] = [:], query: [URLQueryItem] = [],
        body: Body? = nil, options: RequestOptions = .init()
    ) async throws -> APIResponse<Response.Domain> {
        let expected = try await expectedIdentity(options)
        if let refused = await refusedWhileOutdated(endpoint, expected: expected, as: Response.Domain.self) {
            return refused
        }
        let request = try await build(
            endpoint, path: parameters, query: query, body: body, options: options, expected: expected)
        let result: Result<HTTPResponse, TransportError>
        let sent = deviceNow()
        do {
            let response = try await transport.send(request)
            await recordOffset(response, expected: expected, sent: sent, received: deviceNow())
            result = .success(response)
        } catch let error as TransportError {
            result = .failure(error)
        } catch {
            result = .failure(.failed(String(describing: error), requestStarted: true))
        }
        let response = APIClassifier.classify(result, expected: expected) { response in
            if let expected = Self.bodyType(Response.self) {
                let type = response.headers["Content-Type"]?.lowercased() ?? ""
                guard type.hasPrefix(expected) else { throw ContractError.invalid("not \(expected): \(type)") }
            }
            return try Response.decode(response.body, using: WireCoding.decoder()).toDomain()
        }
        if case .success(let value) = result {
            await recordLevels(value, outcome: response.outcome, expected: expected)
        }
        return response
    }

    /// The content type prefix a non-JSON success must have; nil for JSON.
    private static func bodyType(_ response: any WireResponse.Type) -> String? {
        if response == CSVBody.self { return "text/csv" }
        if response == ImageBody.self { return "image/" }
        return nil
    }

    private static func accept(_ response: any WireResponse.Type) -> String {
        if response == CSVBody.self { return "text/csv" }
        if response == ImageBody.self { return "image/*" }
        return "application/json"
    }

    /// `clientOutdated`, without a request, while `levels` knows this build is too old; nil sends.
    private func refusedWhileOutdated<Body, Response, Success>(
        _ endpoint: Endpoint<Body, Response>, expected: ServerIdentity?, as: Success.Type
    ) async -> APIResponse<Success>? {
        guard let levels, !Self.sentWhileOutdated.contains(endpoint.operationId),
            let minimum = await levels.outdatedMinimum()
        else { return nil }
        return APIResponse(
            outcome: .clientOutdated(minimum: minimum), status: nil,
            observed: ObservedIdentity(serverId: nil, epoch: nil),
            expected: expected, bodyIsTrusted: false)
    }

    /// Hands `response`'s API levels to `levels` (client-versions.md §4.1, §4.5), from a response
    /// naming the expected server and epoch, as for the offset: another server's minimum says
    /// nothing about this one.
    private func recordLevels<Success>(
        _ response: HTTPResponse, outcome: APIOutcome<Success>, expected: ServerIdentity?
    )
        async
    {
        guard let levels, Self.fromExpected(response, expected: expected) else { return }
        let outdated: Int? = if case .clientOutdated(let minimum) = outcome { minimum } else { nil }
        let found = ServerLevels(headers: response.headers)
        guard !found.isEmpty || outdated != nil else { return }
        await levels.record(found, outdatedMinimum: outdated)
    }

    /// Whether `response` carries both identity headers, naming `expected` when there is one.
    private static func fromExpected(_ response: HTTPResponse, expected: ServerIdentity?) -> Bool {
        guard let observed = ObservedIdentity(response: response.headers).complete else { return false }
        return expected.map {
            $0.serverId.lowercased() == observed.serverId.lowercased()
                && $0.epoch.lowercased() == observed.epoch.lowercased()
        } ?? true
    }

    /// Hands `response`'s offset sample to `serverOffset` when it qualifies (§5.1 item 2): from a
    /// response with both identity headers, naming the expected server and epoch when there is one
    /// (another server's clock is no sample of this one's).
    private func recordOffset(_ response: HTTPResponse, expected: ServerIdentity?, sent: Int, received: Int) async {
        guard Self.fromExpected(response, expected: expected) else { return }
        guard let serverOffset, let serverTime = RunClock.parseServerTime(response.headers[RunClock.serverTimeHeader]),
            let sample = RunClock.offsetSample(serverTime: serverTime, sent: sent, received: received)
        else { return }
        await serverOffset.record(offsetMs: sample)
    }

    /// The request `send` would make, without sending it. Throws only `APIClientError`.
    public func request<Body, Response>(
        _ endpoint: Endpoint<Body, Response>, path parameters: [String: String] = [:], query: [URLQueryItem] = [],
        body: Body? = nil, options: RequestOptions = .init()
    ) async throws -> HTTPRequest {
        try await build(
            endpoint, path: parameters, query: query, body: body, options: options,
            expected: try await expectedIdentity(options))
    }

    private func expectedIdentity(_ options: RequestOptions) async throws -> ServerIdentity? {
        if let override = options.expecting { return override }
        do {
            return try await identity.currentIdentity()
        } catch {
            throw APIClientError.providerFailed(String(describing: error))
        }
    }

    private func build<Body, Response>(
        _ endpoint: Endpoint<Body, Response>, path parameters: [String: String], query: [URLQueryItem], body: Body?,
        options: RequestOptions, expected: ServerIdentity?
    ) async throws -> HTTPRequest {
        var headers: HTTPHeaders = [
            "Accept": Self.accept(Response.self),
            "Cache-Control": "no-store",
            QuickrHeader.channel: Channel.ios.rawValue,
            QuickrHeader.client: clientHeader,
        ]
        let access: AccessCredentials?
        do {
            access = try await credentials.accessCredentials(for: baseURL)
        } catch {
            throw APIClientError.providerFailed(String(describing: error))
        }
        if let access {
            headers[QuickrHeader.cfAccessClientId] = access.clientId
            headers[QuickrHeader.cfAccessClientSecret] = access.clientSecret
        }
        if endpoint.isMutation {
            guard let expected else { throw APIClientError.noServerIdentity(operationId: endpoint.operationId) }
            headers[QuickrHeader.expectServerId] = expected.serverId
            headers[QuickrHeader.expectEpoch] = expected.epoch
        }

        var data: Data?
        if let body, Body.self != EmptyBody.self {
            do {
                data = try WireCoding.encoder().encode(body)
            } catch {
                throw APIClientError.encodingFailed(
                    operationId: endpoint.operationId, reason: String(describing: error))
            }
            headers["Content-Type"] = "application/json"
        }
        return HTTPRequest(
            method: endpoint.method, url: url(endpoint.path(parameters), query: query), headers: headers, body: data,
            timeout: options.timeout ?? Self.defaultTimeout)
    }

    static func expectedRevision(_ revision: Int?) -> [URLQueryItem] {
        revision.map { [URLQueryItem(name: "expected_revision", value: String($0))] } ?? []
    }

    /// `baseURL` (which may have a path prefix) + the percent-encoded `path` + `query`. A `+` in a
    /// query value (an offset in a date) is encoded, so the server never reads it as a space.
    func url(_ path: String, query: [URLQueryItem]) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        let prefix =
            components.percentEncodedPath.hasSuffix("/")
            ? String(components.percentEncodedPath.dropLast()) : components.percentEncodedPath
        components.percentEncodedPath = prefix + path
        components.queryItems = query.isEmpty ? nil : query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { preconditionFailure("invalid URL from \(baseURL) and \(path)") }
        return url
    }
}

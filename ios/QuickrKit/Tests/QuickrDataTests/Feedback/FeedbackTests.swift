import Foundation
import QuickrCore
import QuickrData
import QuickrTestSupport
import Testing

/// Feedback on iOS (feedback.md §12.4): the query items, the PATCH body, the image
/// request, open sources and kinds, the service's paging and image cache, and the detail's status
/// change and triage save.
@Suite(.timeLimit(.minutes(5))) @MainActor struct FeedbackTests {
    /// The fixtures' item (`shared/fixtures/api/getFeedback.json`).
    static let id = UUID(uuidString: "00000000-0000-4000-8000-000000000014")!

    // MARK: Requests

    @Test func listSendsOneQueryItemPerIncludeAndStatus() async throws {
        let transport = FakeTransport()
        _ = try await APITest.client(transport).listFeedback(
            statuses: [.new, .wontfix], source: .testflight, kind: .crash, include: [.build, .device, .screenshots],
            cursor: "WyIy",
            limit: 30)
        _ = try await APITest.client(transport).listFeedback()
        let query = try #require(transport.requests.first?.url.query(percentEncoded: true))
        #expect(
            query
                == "include=build&include=device&include=screenshots&status=new&status=wontfix&source=testflight"
                + "&kind=crash&cursor=WyIy&limit=30")
        #expect(transport.requests[1].url.query() == nil, "no include: the basics only")
        #expect(transport.requests[1].url.path() == "/api/v1/feedback")
    }

    @Test func getSendsIncludeAll() async throws {
        let transport = FakeTransport()
        _ = try await APITest.client(transport).getFeedback(id: Self.id, include: [.all])
        _ = try await APITest.client(transport).getFeedback(id: Self.id, include: [.crashLog, .sourceData])
        #expect(transport.requests[0].url.path() == "/api/v1/feedback/\(Self.id.wireString)")
        #expect(transport.requests[0].url.query() == "include=all")
        #expect(transport.requests[1].url.query() == "include=crash_log&include=source_data")
    }

    @Test func updateEncodesOnlyTheFieldsSet() throws {
        func json(_ body: FeedbackUpdateDTO) throws -> String {
            let encoder = WireCoding.encoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(body), as: UTF8.self)
        }
        #expect(try json(FeedbackUpdateDTO(status: .triaged)) == #"{"status":"triaged"}"#)
        #expect(try json(FeedbackUpdateDTO()) == "{}")
        #expect(try json(FeedbackUpdateDTO(note: .null, issueURL: .absent)) == #"{"note":null}"#)
        #expect(
            try json(FeedbackUpdateDTO(status: .done, note: .value("Fixed."), issueURL: .value("https://x.test/1")))
                == #"{"issue_url":"https:\/\/x.test\/1","note":"Fixed.","status":"done"}"#)
    }

    @Test func updateDecodingRefusesWhatTheServerRefuses() throws {
        func decode(_ json: String) throws -> FeedbackUpdateDTO {
            try WireCoding.decoder().decode(FeedbackUpdateDTO.self, from: Data(json.utf8))
        }
        #expect(try decode("{}") == FeedbackUpdateDTO())
        #expect(try decode(#"{"note": null, "issue_url": null}"#) == FeedbackUpdateDTO(note: .null, issueURL: .null))
        #expect(throws: (any Error).self) { try decode(#"{"status": null}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"status": "closed"}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"issue_url": "ftp://example.com/1"}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"issue_url": "https://a b"}"#) }
        #expect(throws: (any Error).self) { try decode(#"{"issue_url": "https://"}"#) }
        #expect(FeedbackUpdateDTO.isValidIssueURL("http://example.com/issues/1"))
        #expect(!FeedbackUpdateDTO.isValidIssueURL("HTTPS://example.com"), "the server's pattern is lowercase")
        // Lengths are code points, as the server counts: "e" + U+0301 is one Character, two scalars.
        let accent = "e\u{0301}"
        let long = "https://x.test/" + String(repeating: accent, count: 1017)  // 15 + 2034 = 2049 scalars
        #expect(long.count == 1032 && !FeedbackUpdateDTO.isValidIssueURL(long))
        let note = String(repeating: accent, count: 2001)  // 2001 characters, 4002 scalars
        #expect(throws: (any Error).self) { try decode(#"{"note": "\#(note)"}"#) }
    }

    /// Not `AsyncImage`: the bytes come through the client, with the Access headers.
    @Test func screenshotSendsTheAccessHeadersAndReturnsTheBytes() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let transport = FakeTransport()
        transport.enqueue(.success(Self.image(png)))
        transport.enqueue(
            .success(APITest.response(200, json: "<html>portal</html>", headers: ["Content-Type": "text/html"])))
        let client = APITest.client(
            transport, credentials: AccessCredentials(clientId: "id.access", clientSecret: "s3cret"))
        #expect(try await client.feedbackScreenshot(id: Self.id, index: 0).value == png)
        let request = try #require(transport.requests.first)
        #expect(request.url.path() == "/api/v1/feedback/\(Self.id.wireString)/screenshots/0")
        #expect(request.headers[QuickrHeader.cfAccessClientId] == "id.access")
        #expect(request.headers[QuickrHeader.cfAccessClientSecret] == "s3cret")
        #expect(request.headers[QuickrHeader.client] != nil)
        #expect(request.headers["Accept"] == "image/*")
        guard case .uncertain(.undecodableSuccess) = try await client.feedbackScreenshot(id: Self.id, index: 0).outcome
        else {
            Issue.record("a captive portal is not an image")
            return
        }
    }

    // MARK: Decoding

    @Test func theFixturesMapToTheDomain() throws {
        let detail = try #require(try Self.decode(Endpoints.getFeedback, "getFeedback") as? Feedback)
        #expect(detail.id == Self.id && detail.kind == .screenshot && detail.status == .new)
        #expect(detail.source == .testflight)
        #expect(detail.summary == "The timer skips a lap")
        #expect(detail.comment?.text?.hasPrefix("  The timer skips a lap  \n") == true, "kept as stored")
        #expect(detail.build?.label == "0.4.5 (20261021.194105)")
        #expect(detail.device?.model == "iPhone17_2" && detail.device?.diskBytesTotal == 511_414_849_536)
        #expect(detail.reporter?.displayName == "Test Tester")
        #expect(detail.screenshots?.map(\.available) == [true, false])
        #expect(detail.screenshots?.last?.error == .downloadFailed)
        #expect(detail.ingest?.ingestState == .partial && detail.ingest?.sourceId == "AD8JvKbr0BK0Cj9OnM6WO6I")
        #expect(detail.sourceData == nil && detail.triage?.issueURL == nil)

        let list = try #require(try Self.decode(Endpoints.listFeedback, "listFeedback") as? FeedbackPage)
        #expect(list.items.map(\.kind) == [.screenshot, .crash] && list.nextCursor == nil)
        #expect(list.items.allSatisfy { $0.comment == nil && $0.screenshots == nil && $0.device == nil })

        let data = try #require(try Self.decode(Endpoints.getFeedback, "getFeedback.source_data") as? Feedback)
        guard case .object(let object)? = data.sourceData else {
            Issue.record("source_data is carried through as JSON")
            return
        }
        #expect(object.keys.sorted() == ["asc_build_id", "included", "resource"])
    }

    /// A new source or kind (feedback.md §18) decodes; only the status is closed.
    @Test func anUnknownSourceOrKindStillDecodes() throws {
        let body = try #require(try Fixtures.api("getFeedback").body)
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        object["source"] = "play_store"
        object["kind"] = "review"
        let data = try JSONSerialization.data(withJSONObject: object)
        let item = try #require(try Endpoints.getFeedback.erased.decodeResponse(data) as? Feedback)
        #expect(item.source == .other("play_store") && item.source.label == "Play store")
        #expect(item.kind == .other("review") && item.kind.rawValue == "review" && item.kind.label == "Review")
        #expect(FeedbackSource.other("in-app feedback").label == "In app feedback", "as the PWA's sourceLabel")
        #expect(
            FeedbackSource(rawValue: "testflight") == .testflight && FeedbackSource.testflight.label == "TestFlight")
        #expect(FeedbackKind(rawValue: "crash") == .crash)
    }

    @Test func anUnknownStatusIsAContractError() throws {
        let body = try #require(try Fixtures.api("getFeedback").body)
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        object["status"] = "closed"
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: ContractError.self) { try Endpoints.getFeedback.erased.decodeResponse(data) }
    }

    // MARK: Service and models

    @Test func pagingStopsAtTheLastCursor() async throws {
        let transport = FakeTransport()
        transport.enqueue(.success(Self.page([Self.itemId(1), Self.itemId(2)], next: "c1")))
        transport.enqueue(.success(Self.page([Self.itemId(3)], next: nil)))
        let service = Self.service(transport)
        let model = FeedbackListModel { service }
        await model.refresh()
        #expect(model.items.map(\.id) == [Self.itemId(1), Self.itemId(2)] && model.hasMore && model.loaded)
        await model.loadMore()
        #expect(model.items.map(\.id) == [Self.itemId(1), Self.itemId(2), Self.itemId(3)] && !model.hasMore)
        await model.loadMore()
        #expect(transport.requests.count == 2, "no request after the last page")
        let queries = transport.requests.map { $0.url.query() ?? "" }
        #expect(queries[0] == "include=build&include=device&include=screenshots&limit=30")
        #expect(queries[1] == "include=build&include=device&include=screenshots&cursor=c1&limit=30")
    }

    @Test func theFilterSendsTheStatusAndStartsOver() async throws {
        let transport = FakeTransport()
        transport.enqueue(.success(Self.page([Self.itemId(1)], next: "c1")))
        transport.enqueue(.success(Self.page([], next: nil)))
        let service = Self.service(transport)
        let model = FeedbackListModel { service }
        await model.refresh()
        await model.setFilter(.done)
        #expect(model.items.isEmpty && model.loaded && !model.hasMore && model.filter == .done)
        #expect(transport.requests[1].url.query()?.contains("status=done") == true)
        #expect(transport.requests[1].url.query()?.contains("cursor") == false)
    }

    @Test func offlineIsAFailureTheListShows() async throws {
        let transport = FakeTransport()
        transport.enqueue(.failure(.unreachable("offline")))
        let service = Self.service(transport)
        let model = FeedbackListModel { service }
        await model.refresh()
        #expect(model.error == .offline && !model.loaded && model.items.isEmpty)
    }

    @Test func screenshotsAreKeptInMemory() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let transport = FakeTransport()
        transport.enqueue(.success(Self.image(png)))
        let service = Self.service(transport)
        #expect(service.cachedScreenshot(id: Self.id, index: 0) == nil)
        #expect(try await service.screenshot(id: Self.id, index: 0).get() == png)
        #expect(try await service.screenshot(id: Self.id, index: 0).get() == png)
        #expect(service.cachedScreenshot(id: Self.id, index: 0) == png)
        #expect(transport.requests.count == 1)
        // Another index is another image; a failure isn't cached.
        transport.enqueue(.success(APITest.response(404, json: APITest.problem("not_found"))))
        #expect(await service.screenshot(id: Self.id, index: 1) == .failure(.notFound))
        #expect(service.cachedScreenshot(id: Self.id, index: 1) == nil)
    }

    @Test func aStatusChangeSendsOnePatchAndTheListFollows() async throws {
        let transport = FakeTransport()
        transport.enqueue(.success(Self.page([Self.itemId(1), Self.id], next: nil)))
        let updated = try #require(try Fixtures.api("updateFeedback").body)
        transport.enqueue(.success(APITest.response(200, json: String(decoding: updated, as: UTF8.self))))
        let service = Self.service(transport)
        let list = FeedbackListModel { service }
        await list.refresh()
        let item = try #require(list.items.last)
        let detail = FeedbackDetailModel(id: Self.id, item: item, service: { service }, onUpdate: list.apply)
        #expect(await detail.setStatus(.triaged) == nil)
        #expect(detail.item?.status == .triaged && detail.item?.triage?.note == "Reproduced on 0.4.5.")
        #expect(list.items.last?.status == .triaged)
        let patch = try #require(transport.requests.last)
        #expect(patch.method == .patch && patch.headers[QuickrHeader.expectEpoch] == APITest.fixtureIdentity.epoch)
        #expect(String(decoding: try #require(patch.body), as: UTF8.self) == #"{"status":"triaged"}"#)
    }

    @Test func aFailedStatusChangeRollsBack() async throws {
        let transport = FakeTransport()
        transport.enqueue(.failure(.timedOut(requestStarted: true)))
        let service = Self.service(transport)
        let item = Feedback(id: Self.id, kind: .crash, submittedAt: Date(), status: .new, summary: "")
        var updates: [Feedback] = []
        let detail = FeedbackDetailModel(
            id: Self.id, item: item, service: { service }, onUpdate: { updates.append($0) })
        #expect(await detail.setStatus(.done) == FeedbackService.Failure.offline.message)
        #expect(detail.item?.status == .new && !detail.isSaving && updates.isEmpty)
    }

    /// A detail load that began before a status change keeps the new status, whichever answers
    /// first (the GET may have read the row before the PATCH).
    @Test(arguments: [true, false])
    func aLoadOverlappingAStatusChangeKeepsTheNewStatus(getAnswersLast: Bool) async throws {
        let get = try #require(try Fixtures.api("getFeedback").body)  // status new
        let patch = try #require(try Fixtures.api("updateFeedback").body)  // status triaged
        let transport = HeldGetTransport(get: APITest.response(200, json: String(decoding: get, as: UTF8.self)))
        transport.patch = APITest.response(200, json: String(decoding: patch, as: UTF8.self))
        let service = FeedbackService(client: APITest.client(transport), identity: { APITest.fixtureIdentity })
        let basics = Feedback(id: Self.id, kind: .screenshot, submittedAt: Date(), status: .new, summary: "")
        let detail = FeedbackDetailModel(id: Self.id, item: basics, service: { service })
        let load = Task { await detail.load() }
        await transport.getArrived()
        if getAnswersLast {
            #expect(await detail.setStatus(.triaged) == nil)
            transport.releaseGet()
            await load.value
        } else {
            let save = Task { await detail.setStatus(.triaged) }
            await Task.yield()
            transport.releaseGet()
            await load.value
            #expect(await save.value == nil)
        }
        #expect(detail.item?.status == .triaged)
        #expect(detail.item?.triage?.note == "Reproduced on 0.4.5.")
        #expect(detail.item?.comment != nil, "the rest of the load is kept")
    }

    // MARK: Triage (note and issue link)

    static func triaged(note: String?, issueURL: String?) -> Feedback {
        Feedback(
            id: id, kind: .screenshot, submittedAt: Date(), status: .new, summary: "",
            triage: Feedback.Triage(note: note, issueURL: issueURL, updatedAt: Date()))
    }

    @Test func theTriageFormSendsOnlyWhatChanged() {
        let detail = FeedbackDetailModel(
            id: Self.id, item: Self.triaged(note: " Seen ", issueURL: "https://x.test/1"), service: { nil })
        #expect(
            detail.triageChange(note: " Seen ", issueURL: " https://x.test/1 ") == .unchanged, "the link is trimmed")
        #expect(
            detail.triageChange(note: "Seen", issueURL: "https://x.test/1")
                == .change(FeedbackUpdateDTO(note: .value("Seen"))), "the note as typed")
        #expect(
            detail.triageChange(note: "", issueURL: "") == .change(FeedbackUpdateDTO(note: .null, issueURL: .null)),
            "emptied clears")
        #expect(
            detail.triageChange(note: " Seen ", issueURL: "https://x.test/2")
                == .change(FeedbackUpdateDTO(issueURL: .value("https://x.test/2"))))
        #expect(detail.triageChange(note: " Seen ", issueURL: "ftp://x.test/2") == .invalidIssueURL)
        #expect(detail.triageChange(note: " Seen ", issueURL: "https://x test") == .invalidIssueURL)
        let basics = FeedbackDetailModel(
            id: Self.id, item: Feedback(id: Self.id, kind: .crash, submittedAt: Date(), status: .new, summary: ""),
            service: { nil })
        #expect(basics.triageChange(note: "x", issueURL: "") == .unchanged, "nothing before the triage is loaded")
    }

    @Test func savingTheTriageSendsOnePatchAndTheAnswerWins() async throws {
        let transport = FakeTransport()
        let updated = try #require(try Fixtures.api("updateFeedback").body)
        transport.enqueue(.success(APITest.response(200, json: String(decoding: updated, as: UTF8.self))))
        let service = Self.service(transport)
        var updates: [Feedback] = []
        let detail = FeedbackDetailModel(
            id: Self.id, item: Self.triaged(note: nil, issueURL: nil), service: { service },
            onUpdate: { updates.append($0) })
        #expect(
            await detail.saveTriage(
                note: "Reproduced on 0.4.5.", issueURL: "https://github.com/Richard-Lynch/quickr/issues/1") == nil)
        #expect(transport.requests.count == 1)
        let patch = try #require(transport.requests.first)
        #expect(patch.method == .patch)
        let sent = try #require(patch.body)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: String])
        #expect(
            body == ["note": "Reproduced on 0.4.5.", "issue_url": "https://github.com/Richard-Lynch/quickr/issues/1"])
        #expect(detail.item?.triage?.note == "Reproduced on 0.4.5." && detail.item?.status == .triaged)
        #expect(updates.count == 1)
        #expect(
            await detail.saveTriage(
                note: "Reproduced on 0.4.5.", issueURL: "https://github.com/Richard-Lynch/quickr/issues/1") == nil)
        #expect(transport.requests.count == 1, "unchanged: nothing sent")
    }

    @Test func aFailedTriageSaveRollsBackAndAnInvalidLinkSendsNothing() async throws {
        let transport = FakeTransport()
        transport.enqueue(.failure(.timedOut(requestStarted: true)))
        let service = Self.service(transport)
        let detail = FeedbackDetailModel(
            id: Self.id, item: Self.triaged(note: "Old", issueURL: nil), service: { service })
        #expect(await detail.saveTriage(note: "Old", issueURL: "ftp://x") == FeedbackDetailModel.invalidIssueURLMessage)
        #expect(transport.requests.isEmpty)
        #expect(await detail.saveTriage(note: "New", issueURL: "") == FeedbackService.Failure.offline.message)
        #expect(detail.item?.triage?.note == "Old" && !detail.isSaving)
    }

    @Test func aFilteredListDropsARowThatLeavesTheFilter() async throws {
        let transport = FakeTransport()
        transport.enqueue(.success(Self.page([], next: nil)))
        transport.enqueue(.success(Self.page([Self.id], next: nil)))
        let service = Self.service(transport)
        let list = FeedbackListModel { service }
        await list.refresh()
        await list.setFilter(.new)
        var moved = try #require(list.items.first)
        moved.status = .done
        list.apply(moved)
        #expect(list.items.isEmpty)
    }

    // MARK: Helpers

    static func itemId(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))! }

    static func decode<Body, Response>(_ endpoint: Endpoint<Body, Response>, _ fixture: String) throws
        -> any Sendable
    {
        try endpoint.erased.decodeResponse(try #require(try Fixtures.api(fixture).body))
    }

    static func service(_ transport: FakeTransport) -> FeedbackService {
        FeedbackService(client: APITest.client(transport), identity: { APITest.fixtureIdentity })
    }

    static func image(_ data: Data) -> HTTPResponse {
        var response = APITest.response(200, headers: ["Content-Type": "image/png"])
        response.body = data
        return response
    }

    /// A listFeedback page of basics-only items, all `new` screenshots.
    static func page(_ ids: [UUID], next: String?) -> HTTPResponse {
        let items = ids.map { id in
            #"{"id": "\#(id.wireString)", "source": "testflight", "kind": "screenshot", "submitted_at": "2026-12-02T09:15:30Z", "status": "new", "summary": "", "comment": null, "device": null, "build": null, "reporter": null, "triage": null, "screenshots": null, "crash_log": null, "ingest": null, "source_data": null}"#
        }
        let cursor = next.map { "\"\($0)\"" } ?? "null"
        return APITest.response(
            200, json: #"{"items": [\#(items.joined(separator: ", "))], "next_cursor": \#(cursor)}"#)
    }
}

/// Holds every GET until `releaseGet()`; answers a PATCH at once.
private final class HeldGetTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private let getResponse: HTTPResponse
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var arrived = false
    var patch = HTTPResponse(status: 500)

    init(get: HTTPResponse) { getResponse = get }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard request.method == .get else { return patch }
        await withCheckedContinuation { continuation in
            lock.withLock {
                held.append(continuation)
                arrived = true
                for arrival in arrivals { arrival.resume() }
                arrivals = []
            }
        }
        return getResponse
    }

    func getArrived() async {
        await withCheckedContinuation { continuation in
            lock.withLock { if arrived { continuation.resume() } else { arrivals.append(continuation) } }
        }
    }

    func releaseGet() {
        lock.withLock {
            for continuation in held { continuation.resume() }
            held = []
        }
    }
}

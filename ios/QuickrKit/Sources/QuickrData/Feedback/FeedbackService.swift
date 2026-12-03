import Foundation
import QuickrCore

/// Feedback from every source for Settings ▸ Feedback (feedback.md §12.2): pages, one item, the
/// triage PATCH (status, note, issue link), and screenshot bytes. Online only: nothing is stored, no outbox. Built per bind with the
/// session's sender, so every request carries the Access credentials, `X-QuickR-Client` and the
/// level gate, and is checked against the bound store's identity. Screenshots are kept in memory
/// (`"<id>/<index>"`) for the life of the bind; another server is another service.
public final class FeedbackService: Sendable {
    public enum Failure: Error, Sendable, Hashable {
        /// No connection.
        case offline
        /// The server's data changed under the store; the coordinator is resyncing.
        case resyncing
        case notFound
        case failed(String)

        public var message: String {
            switch self {
            case .offline: "Feedback needs a connection."
            case .resyncing: "trackR is resyncing, try again in a moment."
            case .notFound: "This feedback is gone."
            case .failed(let message): message
            }
        }
    }

    /// The list screens' page size and groups (§12.3).
    public static let pageSize = 30
    public static let listInclude: [FeedbackInclude] = [.build, .device, .screenshots]

    let client: APIClient
    let identity: @Sendable () async -> ServerIdentity?
    let requestSync: @Sendable () async -> Void
    private let images = ScreenshotCache()

    /// `identity` is the bound store's (reads are checked against it; the PATCH sends it as its
    /// precondition); nil before bootstrap. `requestSync` asks the coordinator for a run after an
    /// identity or epoch mismatch.
    public init(
        client: APIClient, identity: @escaping @Sendable () async -> ServerIdentity?,
        requestSync: @escaping @Sendable () async -> Void = {}
    ) {
        self.client = client
        self.identity = identity
        self.requestSync = requestSync
    }

    /// One page, newest first. Pass the previous page's `nextCursor` with the same filters.
    public func page(
        statuses: [FeedbackStatus] = [], include: [FeedbackInclude] = listInclude, cursor: String? = nil,
        limit: Int = pageSize
    ) async -> Result<FeedbackPage, Failure> {
        await call { options in
            try await client.listFeedback(
                statuses: statuses, include: include, cursor: cursor, limit: limit, options: options)
        }
    }

    /// One item with every group but `source_data` (the detail screen).
    public func item(id: UUID, include: [FeedbackInclude] = [.all]) async -> Result<Feedback, Failure> {
        await call { options in try await client.getFeedback(id: id, include: include, options: options) }
    }

    /// One PATCH; the answer has the basics and `triage`.
    public func update(id: UUID, _ body: FeedbackUpdateDTO) async -> Result<Feedback, Failure> {
        await call { options in try await client.updateFeedback(id: id, body, options: options) }
    }

    /// A screenshot's bytes, from memory when already loaded.
    public func screenshot(id: UUID, index: Int) async -> Result<Data, Failure> {
        let key = "\(id.wireString)/\(index)"
        if let data = images.data(for: key) { return .success(data) }
        let result = await call { options in try await client.feedbackScreenshot(id: id, index: index, options: options)
        }
        if case .success(let data) = result { images.store(data, for: key) }
        return result
    }

    /// The bytes already in memory, if any (to show without a placeholder).
    public func cachedScreenshot(id: UUID, index: Int) -> Data? {
        images.data(for: "\(id.wireString)/\(index)")
    }

    private func call<Value: Sendable>(_ send: (RequestOptions) async throws -> APIResponse<Value>) async
        -> Result<Value, Failure>
    {
        let response: APIResponse<Value>
        do {
            response = try await send(RequestOptions(expecting: await identity()))
        } catch APIClientError.noServerIdentity {
            return .failure(.failed("trackR isn’t connected to this server yet."))
        } catch {
            return .failure(.failed(String(describing: error)))
        }
        switch response.outcome {
        case .success(let value):
            return .success(value)
        case .identityMismatch, .epochMismatch:
            await requestSync()
            return .failure(.resyncing)
        case .retryable(.noResponse), .uncertain(.noResponse):
            return .failure(.offline)
        case .notFound:
            return .failure(.notFound)
        default:
            return .failure(.failed(response.message ?? "Could not load feedback"))
        }
    }
}

/// `NSCache` is thread-safe; it just isn't marked `Sendable`.
private final class ScreenshotCache: @unchecked Sendable {
    private let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    func data(for key: String) -> Data? { cache.object(forKey: key as NSString) as Data? }

    func store(_ data: Data, for key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }
}

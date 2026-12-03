import Foundation
import Observation
import QuickrCore

/// Settings ▸ Feedback (feedback.md §12.3), every source: newest first, a status filter, the next page when the
/// last row appears. Online only; nothing is cached but the rows on screen.
@MainActor @Observable
public final class FeedbackListModel {
    public private(set) var items: [Feedback] = []
    /// The last page's cursor; nil once the last page is in (or before the first).
    public private(set) var nextCursor: String?
    /// Whether a load for the current filter has succeeded (so an empty list means "none").
    public private(set) var loaded = false
    public private(set) var isLoading = false
    /// The last load's failure; cleared by the next success.
    public private(set) var error: FeedbackService.Failure?
    /// Nil shows every status.
    public private(set) var filter: FeedbackStatus?

    /// Counts loads: an answer for an older filter or refresh is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let service: @MainActor () -> FeedbackService?

    /// `service` is the bound session's (`session.feedback`), read at every load.
    public init(service: @escaping @MainActor () -> FeedbackService?) {
        self.service = service
    }

    public var hasMore: Bool { nextCursor != nil }

    /// The first page for the filter, replacing the rows (pull to refresh too).
    public func refresh() async {
        generation += 1
        let mine = generation
        guard let service = service() else {
            isLoading = false
            error = .failed("Connect a server to see feedback.")
            return
        }
        isLoading = true
        let result = await service.page(statuses: filter.map { [$0] } ?? [])
        guard mine == generation else { return }
        isLoading = false
        switch result {
        case .success(let page):
            items = page.items
            nextCursor = page.nextCursor
            loaded = true
            error = nil
        case .failure(let failure):
            error = failure
        }
    }

    /// The next page, appended; nothing once the last page is in or while a load runs.
    public func loadMore() async {
        guard let cursor = nextCursor, !isLoading, let service = service() else { return }
        let mine = generation
        isLoading = true
        let result = await service.page(statuses: filter.map { [$0] } ?? [], cursor: cursor)
        guard mine == generation else { return }
        isLoading = false
        switch result {
        case .success(let page):
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            nextCursor = page.nextCursor
            error = nil
        case .failure(let failure):
            error = failure
        }
    }

    /// Shows only `status` (nil: all) and loads its first page.
    public func setFilter(_ status: FeedbackStatus?) async {
        guard status != filter else { return }
        filter = status
        items = []
        nextCursor = nil
        loaded = false
        error = nil
        await refresh()
    }

    /// A status change made on the detail screen: the row follows it, or leaves a filtered list.
    public func apply(_ updated: Feedback) {
        guard let index = items.firstIndex(where: { $0.id == updated.id }) else { return }
        if let filter, updated.status != filter {
            items.remove(at: index)
        } else {
            items[index].status = updated.status
        }
    }
}

/// One feedback item in full (`include=all`) and its triage (§12.3): the status picker shows the
/// new status at once and sends one PATCH `{status}`; the note and issue link are saved together,
/// one PATCH with only the fields that changed. Each shows at once and rolls back if it fails.
/// The issue link is only ever set here, by hand (owner decision 2).
@MainActor @Observable
public final class FeedbackDetailModel {
    public let id: UUID
    public private(set) var item: Feedback?
    public private(set) var error: FeedbackService.Failure?
    public private(set) var isSaving = false

    @ObservationIgnored private let service: @MainActor () -> FeedbackService?
    @ObservationIgnored private let onUpdate: @MainActor (Feedback) -> Void
    /// Counts status changes: a load that began before one keeps the status and triage on screen
    /// (its answer may predate the PATCH).
    @ObservationIgnored private var changes = 0

    /// `onUpdate` gets the item after a status change succeeded (the list follows it).
    public init(
        id: UUID, item: Feedback? = nil, service: @escaping @MainActor () -> FeedbackService?,
        onUpdate: @escaping @MainActor (Feedback) -> Void = { _ in }
    ) {
        self.id = id
        self.item = item
        self.service = service
        self.onUpdate = onUpdate
    }

    public func load() async {
        guard let service = service() else {
            error = .failed("Connect a server to see feedback.")
            return
        }
        let before = changes
        switch await service.item(id: id) {
        case .success(var loaded):
            if changes != before, let item {
                loaded.status = item.status
                loaded.triage = item.triage
            }
            item = loaded
            error = nil
        case .failure(let failure):
            error = failure
        }
    }

    /// What the triage form would send, against what is stored.
    public enum TriageChange: Sendable, Hashable {
        case unchanged
        /// The issue link isn't `http(s)://` without whitespace (the server's check).
        case invalidIssueURL
        case change(FeedbackUpdateDTO)
    }

    /// The PWA's `changes`: the note is compared as typed (the stored one keeps its whitespace),
    /// the link trimmed; an emptied field clears (`null`). Before `triage` is loaded, nothing.
    public func triageChange(note: String, issueURL: String) -> TriageChange {
        guard let triage = item?.triage else { return .unchanged }
        let url = issueURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = FeedbackUpdateDTO()
        if note != (triage.note ?? "") { body.note = note.isEmpty ? .null : .value(note) }
        if url != (triage.issueURL ?? "") {
            if url.isEmpty {
                body.issueURL = .null
            } else if FeedbackUpdateDTO.isValidIssueURL(url) {
                body.issueURL = .value(url)
            } else {
                return .invalidIssueURL
            }
        }
        return body == FeedbackUpdateDTO() ? .unchanged : .change(body)
    }

    /// Saves the note and issue link (one PATCH, only what changed); nil when saved or unchanged,
    /// else the message (both are back as they were).
    public func saveTriage(note: String, issueURL: String) async -> String? {
        guard !isSaving else { return nil }
        let body: FeedbackUpdateDTO
        switch triageChange(note: note, issueURL: issueURL) {
        case .unchanged: return nil
        case .invalidIssueURL: return Self.invalidIssueURLMessage
        case .change(let change): body = change
        }
        guard let service = service() else { return "Connect a server to save the triage." }
        let previous = item?.triage
        changes += 1
        if var triage = previous {
            if case .value(let text) = body.note { triage.note = text } else if body.note == .null { triage.note = nil }
            if case .value(let url) = body.issueURL {
                triage.issueURL = url
            } else if body.issueURL == .null {
                triage.issueURL = nil
            }
            item?.triage = triage
        }
        isSaving = true
        defer { isSaving = false }
        switch await service.update(id: id, body) {
        case .success(let updated):
            item?.status = updated.status
            item?.triage = updated.triage
            if let item { onUpdate(item) }
            return nil
        case .failure(let failure):
            item?.triage = previous
            return failure.message
        }
    }

    public static let invalidIssueURLMessage = "Use an http:// or https:// link without spaces."

    /// Sets the status; nil when saved, else the message (the status is back as it was).
    public func setStatus(_ status: FeedbackStatus) async -> String? {
        guard var current = item, current.status != status, !isSaving else { return nil }
        guard let service = service() else { return "Connect a server to change the status." }
        let previous = current.status
        changes += 1
        current.status = status
        item = current
        isSaving = true
        defer { isSaving = false }
        switch await service.update(id: id, FeedbackUpdateDTO(status: status)) {
        case .success(let updated):
            item?.status = updated.status
            item?.triage = updated.triage
            if let item { onUpdate(item) }
            return nil
        case .failure(let failure):
            item?.status = previous
            return failure.message
        }
    }
}

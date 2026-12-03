import Foundation
import Observation
import QuickrCore

/// Settings ▸ Feedback (feedback.md §12.3): newest first, a status filter, the next page when the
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

/// One feedback item in full (`include=all`) and its status change (§12.3): the picker shows the
/// new status at once, sends one PATCH `{status}`, and rolls back if it fails.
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

import Foundation
import QuickrCore
import os

/// Entry writes that aren't an edit of its answers (docs/specs/run-epic.md §1.4, §4.2): the
/// bad-data flag. Like `RunActions.Writer`, it holds the write so screens and tests can build one
/// without a session; `init(store:outbox:)` is the real one (`AppSession.entryActions`).
public struct EntryActions: Sendable {
    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "entry-actions")

    /// `(excluded, entryId)`: enqueues the update; nil when nothing was enqueued.
    public var write: @Sendable (Bool, UUID) async throws -> OutboxEnqueueResult?

    public init(write: @escaping @Sendable (Bool, UUID) async throws -> OutboxEnqueueResult? = { _, _ in nil }) {
        self.write = write
    }

    /// The entry outbox's: an `entry.update` carrying only `excluded` (it works offline, coalesces
    /// with the entry's other unsent updates, and needs API level 4: `OutboxItem.needsLevel`),
    /// then `flush`. Nothing is enqueued (nil) when the entry isn't in the store's view.
    public init(
        store: LocalStore, outbox: Outbox, origin: OutboxOrigin = .app,
        flush: @escaping @Sendable () async -> Void = {}
    ) {
        self.init(write: { excluded, entryId in
            let id = entryId.wireString
            guard let entry = try await store.writer.read({ db in try StoreView.entry(db, id: id) }) else { return nil }
            let result = try await outbox.updateEntry(
                id: entryId, topicId: entry.entry.topicId, patch: EntryUpdateDTO(excluded: excluded), origin: origin)
            await flush()
            return result
        })
    }

    /// Flags entry `entryId` as bad data, or clears the flag. Nil when nothing was enqueued (the
    /// entry isn't here) or the write failed (logged).
    @discardableResult
    public func setExcluded(_ excluded: Bool, entryId: UUID) async -> OutboxEnqueueResult? {
        do {
            return try await write(excluded, entryId)
        } catch {
            Self.log.error("setExcluded failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

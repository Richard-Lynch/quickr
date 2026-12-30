import Foundation
import QuickrCore
import os

/// Entry writes that aren't an edit of its answers (docs/specs/run-epic.md §1.4, §4.2): the
/// bad-data flag. Like `RunActions.Writer`, it holds the session's write so screens and tests can
/// build one without a session.
///
/// Skeleton: the default writer writes nothing. Stream 2 (ports) backs it with the entry outbox
/// (an `entry.update` carrying `excluded`, level 4).
public struct EntryActions: Sendable {
    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "entry-actions")

    /// `(excluded, entryId)`: enqueues the update; nil when nothing was enqueued.
    public var write: @Sendable (Bool, UUID) async throws -> OutboxEnqueueResult?

    public init(write: @escaping @Sendable (Bool, UUID) async throws -> OutboxEnqueueResult? = { _, _ in nil }) {
        self.write = write
    }

    /// Flags entry `entryId` as bad data, or clears the flag. Nil when nothing was enqueued (in
    /// the skeleton: always) or the write failed.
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

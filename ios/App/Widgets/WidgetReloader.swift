import Foundation
import OSLog
import QuickrCore
import QuickrData
import WidgetKit

/// Keeps the Home and Lock Screen widgets and the Controls in step with the active store, within
/// WidgetKit's reload budget: on any topic, outbox, run or sync-state change (a log, an edit, a sync, a
/// new clock skew, a server switch) it reads what the
/// widgets show and reloads their timelines only when that changed (`WidgetFingerprint`). Changes
/// that come in a burst (a sync applying many rows) are read once, `settle` after the last.
@MainActor
final class WidgetReloader {
    private var timelines = WidgetReloadGate<WidgetFingerprint>()
    private var controls = WidgetReloadGate<ControlFingerprint>()
    private let reloadTimelines: () -> Void
    private let reloadControls: () -> Void
    private let checked: ([WidgetTopic]) -> Void
    private let settle: Duration
    private var pending: Task<Void, Never>?

    /// Timelines and Controls reload separately, each only when what it shows changed. `checked`
    /// gets what each completed check read, after its reloads (a test waits on the state it wrote,
    /// not on the clock).
    init(
        settle: Duration = .seconds(1),
        reloadTimelines: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        reloadControls: @escaping () -> Void = { ControlCenter.shared.reloadAllControls() },
        checked: @escaping ([WidgetTopic]) -> Void = { _ in }
    ) {
        self.settle = settle
        self.reloadTimelines = reloadTimelines
        self.reloadControls = reloadControls
        self.checked = checked
    }

    /// Follows `store` until it closes or the task is cancelled (the next binding follows its own).
    /// `refresh` makes a cross-process trigger stream: one for each observation, since a stream
    /// has one consumer.
    func observe(_ store: LocalStore, refresh: (() -> AsyncStream<Void>)? = nil) async {
        let reader = WidgetReader(store: store)
        let (topicsRefresh, runsRefresh, syncRefresh) = (refresh?(), refresh?(), refresh?())
        async let topics: Void = follow(store.observeTopics(refresh: topicsRefresh), reader)
        async let outbox: Void = follow(store.observeOutbox(), reader)
        // The skew moves due state (sync-protocol.md §10): a pull that changes only it reloads too.
        // So does `client_outdated_min` ("Update trackR", client-versions.md §4.1), which another
        // process may write (a widget's or intent's send refused with 426): hence the refresh.
        async let syncState: Void = follow(store.observeSyncState(refresh: syncRefresh), reader)
        // A run another device moved (a sync) changes the timed widgets too (timers.md §11.3).
        async let runs: Void = follow(store.observeLocalRuns(refresh: runsRefresh), reader)
        _ = await (topics, outbox, syncState, runs)
        pending?.cancel()
    }

    private func follow<Element>(_ changes: AsyncThrowingStream<Element, any Error>, _ reader: WidgetReader) async {
        do {
            for try await _ in changes { changed(reader) }
        } catch {
            // the store closed (reset, server switch): the next binding follows its own
        }
    }

    private func changed(_ reader: WidgetReader) {
        pending?.cancel()
        pending = Task { [weak self, settle] in
            do { try await Task.sleep(for: settle) } catch { return }
            await self?.check(reader)
        }
    }

    private func check(_ reader: WidgetReader) async {
        do {
            let shown = try await reader.dueList(now: Date())
            guard !Task.isCancelled else { return }
            if timelines.shouldReload(WidgetFingerprint(shown)) {
                reloadTimelines()
                RunLatency.shared.mark(.widget)  // run-epic.md §3.1: the reload is requested
            }
            if controls.shouldReload(ControlFingerprint(shown)) { reloadControls() }
            checked(shown)
        } catch {
            WidgetReloader.log.error("widget state unreadable: \(String(describing: error), privacy: .public)")
        }
    }

    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "widgets")
}

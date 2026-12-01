import Foundation
import QuickrCore
import QuickrData
import QuickrUI
import Synchronization
import Testing

@testable import QuickR

/// A theme change (themes.md §3.3, §3.4): stored for this iPhone and its extensions, applied at
/// once, the widgets and Controls reloaded, and each active Live Activity re-posted unchanged.
/// It switches the shared runtime, so it runs serialized and puts the default back.
@MainActor @Suite(.serialized) struct ThemeChangeTests {
    @Test func aChangeIsStoredAppliedAndRefreshesEverySurface() async throws {
        defer { ThemeRuntime.shared.set(ThemeCatalog.defaultID) }
        let suite = "theme-tests-\(UUID().uuidString)"
        let themeDefaults = try #require(UserDefaults(suiteName: suite))
        defer { themeDefaults.removePersistentDomain(forName: suite) }
        let center = ThemeActivityCenter()
        let environment = AppEnvironment.live(
            location: StoreLocation(root: FileManager.default.temporaryDirectory.appending(path: suite)),
            defaults: UserDefaults(suiteName: "\(suite)-settings")!, themeDefaults: themeDefaults,
            keychain: InMemoryKeychain(), categoryCenter: nil, activityCenter: center)
        var reloads = 0
        environment.reloadWidgetsForTheme = { reloads += 1 }
        #expect(environment.settings.appTheme == ThemeCatalog.defaultID, "nothing stored: the default")

        await environment.setTheme("pine")
        #expect(themeDefaults.string(forKey: ThemeRuntime.defaultsKey) == "pine", "stored where the extension reads")
        #expect(environment.settings.appTheme == "pine")
        #expect(ThemeRuntime.shared.current.id == "pine", "applied at once")
        #expect(reloads == 1, "widgets and Controls reloaded")
        let updates = await center.updates
        #expect(updates.map(\.id) == ["live"], "the active activity re-posted; the stale and ended ones not")
        #expect(updates.map(\.state) == [ThemeActivityCenter.state], "unchanged")
        #expect(updates.map(\.staleDate) == [ThemeActivityCenter.staleDate], "its stale date kept")

        await environment.setTheme("pine")
        #expect(reloads == 1, "the same theme again does nothing")
        #expect(await center.updates.count == 1)

        await environment.setTheme("no-such-theme")
        #expect(environment.settings.appTheme == ThemeCatalog.defaultID, "an unknown id is the default")
        #expect(ThemeRuntime.shared.current.id == ThemeCatalog.defaultID)

        let reread = AppSettings(defaults: UserDefaults(suiteName: "\(suite)-other")!, themeDefaults: themeDefaults)
        #expect(reread.appTheme == ThemeCatalog.defaultID, "the next launch reads what was stored")
    }
}

/// Three activities (showing, stale, ended) whose updates are recorded.
private actor ThemeActivityCenter: RunActivityCenter {
    struct Update: Sendable {
        var id: String
        var state: RunActivityState
        var staleDate: Date
    }

    static let staleDate = Date(timeIntervalSince1970: 1_000_000)

    static let state = RunActivityState(
        runId: "00000000-0000-4000-8000-0000000000aa", revision: 3, status: "running", startedAt: 0, seg: 0,
        segStartedAt: 0, label: "A", stepIndex: 0, stepCount: 2, nextLabel: "B", pausedAt: nil, pausedMsBeforeSeg: 0,
        pausedMsInSeg: 0, endedAt: nil, activeMs: nil)

    private(set) var updates: [Update] = []

    func areActivitiesEnabled() -> Bool { true }

    func activities() -> [RunActivityRecord] {
        let attributes = RunActivityAttributes(serverId: "s", topicId: "t", topicName: "Morning")
        return [("live", .active), ("stale", .stale), ("ended", .ended)].map { id, phase in
            RunActivityRecord(id: id, attributes: attributes, state: Self.state, staleDate: Self.staleDate, phase: phase)
        }
    }

    func request(_ attributes: RunActivityAttributes, _ state: RunActivityState, staleDate: Date) -> String { "x" }
    func update(id: String, _ state: RunActivityState, staleDate: Date) {
        updates.append(Update(id: id, state: state, staleDate: staleDate))
    }
    func end(id: String, _ state: RunActivityState, dismissal: RunActivityDismissal) {}
}

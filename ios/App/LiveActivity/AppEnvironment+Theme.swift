import Foundation
import QuickrCore
import QuickrData
import QuickrUI

extension AppEnvironment {
    /// Settings ▸ Appearance ▸ Theme (themes.md §3.3, §3.4): stores the theme for this iPhone and its
    /// extensions, repaints the app at once (Observation; no navigation reset), reloads the widgets
    /// and Controls, and re-posts each showing Live Activity's content so the Lock Screen repaints
    /// without waiting for the next update. The content is unchanged: the extension reads the theme
    /// when it renders, and a local update costs no push budget.
    func setTheme(_ id: String) async {
        let resolved = ThemeRuntime.resolve(id).id
        guard resolved != settings.appTheme || resolved != ThemeRuntime.shared.current.id else { return }
        settings.appTheme = resolved
        ThemeRuntime.shared.set(resolved)
        reloadWidgetsForTheme()
        await repostLiveActivities()
    }

    /// Every live activity's current content again, with a fresh stale date (as every local update).
    func repostLiveActivities() async {
        let stale = Date.now.addingTimeInterval(RunActivityContent.staleSeconds)
        for record in await activityCenter.activities() where record.phase.isLive {
            await activityCenter.update(id: record.id, record.state, staleDate: stale)
        }
    }
}

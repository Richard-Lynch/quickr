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
        await liveActivities.repost()
    }
}

#if DEBUG
import Foundation
import QuickrUI

/// DEBUG launch arguments for app themes (themes.md §3.3, §7.3).
enum ThemeLaunch {
    /// `-QuickrTheme <id>` renders that theme without storing it (UI tests, screenshots).
    static func apply(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard let i = arguments.firstIndex(of: "-QuickrTheme"), i + 1 < arguments.count else { return }
        ThemeRuntime.shared.set(arguments[i + 1])
    }

    /// UI tests' theme suite: the app's own, so a test can't leave a theme for the widgets or the
    /// next test, kept across a relaunch only with `-QuickrKeepTheme` (AppearanceUITests'
    /// persistence check); otherwise each launch starts on the default. `-QuickrSharedTheme` uses
    /// the App Group's instead, so the extensions render it (Lock Screen evidence, §7.3 TU).
    static func uiTestDefaults(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> UserDefaults {
        let defaults =
            arguments.contains("-QuickrSharedTheme")
            ? AppGroup.defaults : UserDefaults(suiteName: "quickr.uitest.theme") ?? .standard
        if !arguments.contains("-QuickrKeepTheme") { defaults.removeObject(forKey: ThemeRuntime.defaultsKey) }
        return defaults
    }

    /// `-QuickrThemeSpike` shows `ThemeSpikeView`, TI's repaint gate.
    static var showsSpike: Bool { ProcessInfo.processInfo.arguments.contains("-QuickrThemeSpike") }
}
#endif

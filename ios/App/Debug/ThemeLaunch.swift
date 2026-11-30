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

    /// `-QuickrThemeSpike` shows `ThemeSpikeView`, TI's repaint gate.
    static var showsSpike: Bool { ProcessInfo.processInfo.arguments.contains("-QuickrThemeSpike") }
}
#endif

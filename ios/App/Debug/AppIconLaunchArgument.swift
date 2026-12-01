#if DEBUG
import OSLog
import UIKit

/// `-QuickrAppIcon <id>` sets the app icon at launch (themes.md §7.3, IA): `AppIcons`' id, the
/// default for the primary icon. For proving the alternate icon sets on the simulator before the
/// picker exists, and for UI tests. iOS shows its own "You have changed the icon" alert.
enum AppIconLaunchArgument {
    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "app-icon")

    @MainActor static func applyIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-QuickrAppIcon"), i + 1 < args.count else { return }
        guard let icon = AppIcons.all.first(where: { $0.id == args[i + 1] }) else {
            log.error("-QuickrAppIcon: no icon \(args[i + 1], privacy: .public)")
            return
        }
        let app = UIApplication.shared
        guard app.supportsAlternateIcons, app.alternateIconName != icon.alternateName else { return }
        // Called while the launch is still settling, iOS cancels the change (NSCocoaErrorDomain
        // 3072): wait until the app is active and the first frame is up. A cancelled task (the view
        // went away) or an app that never became active changes nothing.
        do {
            for _ in 0..<50 where app.applicationState != .active {
                try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(500))
        } catch {
            return
        }
        guard app.applicationState == .active else {
            log.error("-QuickrAppIcon \(icon.id, privacy: .public): the app never became active")
            return
        }
        do {
            try await app.setAlternateIconName(icon.alternateName)
            AppIconSelection.shared.refresh()  // the Settings row and the picker follow
            log.info("-QuickrAppIcon: set \(icon.id, privacy: .public)")
        } catch {
            log.error("-QuickrAppIcon \(icon.id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }
}
#endif

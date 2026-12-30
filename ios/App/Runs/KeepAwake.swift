import UIKit

/// Keeps the screen on while a running clock is on screen (the run screen, the home card): each
/// such surface retains while it shows one and releases when it stops (`runTicking`), and the
/// idle timer is off while any holds. A paused or closed clock doesn't hold, so the phone sleeps
/// as usual then; iOS ignores the flag while the app isn't frontmost.
@MainActor
enum KeepAwake {
    private static var holders = 0

    static func retain() {
        holders += 1
        UIApplication.shared.isIdleTimerDisabled = true
    }

    static func release() {
        holders = max(0, holders - 1)
        if holders == 0 { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

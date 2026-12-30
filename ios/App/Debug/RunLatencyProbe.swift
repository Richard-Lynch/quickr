#if DEBUG
import QuickrData
import SwiftUI

/// `-QuickrRunLatency` (with `-QuickrUITest`): the `RunLatency` summary as the label of
/// `perf.runLatency`, read by `PerfRunTapUITests`. One point of the screen, taking no touches.
struct RunLatencyProbe: View {
    static var isRequested: Bool {
        UITestLaunch.isActive && ProcessInfo.processInfo.arguments.contains("-QuickrRunLatency")
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: RunLatency.shared.report(notes: false)))
                .accessibilityIdentifier("perf.runLatency")
        }
        .allowsHitTesting(false)
    }
}
#endif

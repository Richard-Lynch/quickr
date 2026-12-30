import QuartzCore
import QuickrData
import SwiftUI

/// `tap.frame` (run-epic.md §3.1): the display's next tick after a view saw its run change. The
/// tick is when that frame is committed; the glass shows it a refresh later, which no app can
/// time.
@MainActor
final class RunLatencyFrameProbe: NSObject {
    static let shared = RunLatencyFrameProbe()

    private var link: CADisplayLink?

    /// Marks the frame at the next tick; one link however many views ask.
    func arm() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        link.invalidate()
        self.link = nil
        RunLatency.shared.mark(.frame)
    }
}

extension View {
    /// Times the first frame after `value` (the run this view draws) changes.
    func runLatencyFrame<Value: Equatable>(_ value: Value) -> some View {
        onChange(of: value) { RunLatencyFrameProbe.shared.arm() }
    }
}

import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// The hold pad (a prototype): one press records a whole cycle of a run whose laps are typed.
/// Press and hold opens the first lap type ("Inhale"); still holding, slide right for the second
/// ("Hold") or left for the third ("Exhale"), both optional; lift opens the last ("Rest"), from
/// any stage.
///
/// A lap can't name its type: the types rotate in the timer's order (timers2.md §1.1). So the pad
/// sends as many Lap taps as it takes to reach the stage (`RunPresentation.lapsToReach`), and a
/// stage passed over is recorded as a lap of no length. The stages only move forward within a
/// press. The Lap button stays, and does for VoiceOver what the pad does, so the pad is hidden
/// from it.
struct HoldPad: View {
    let run: LocalRun
    /// True while a finger is on the pad: the screen stops scrolling under it.
    @Binding var pressed: Bool
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.topicTheme) private var theme
    /// The lap type the pad has asked for last, ahead of the view catching up; nil once it has.
    @State private var asked: String?
    /// The pad's writes, one after the other.
    @State private var chain: Task<Void, Never>?
    @State private var stages = 0
    /// True while the gesture lasts; SwiftUI resets it when the system cancels the gesture too (an
    /// alert, a call), which `onEnded` never hears of.
    @GestureState private var down = false

    /// How far a slide goes before it counts.
    private static let slide: CGFloat = 64

    /// Whether `run` can use the pad: running, with at least two lap types and a typed lap open.
    static func offered(_ run: LocalRun) -> Bool {
        guard run.status == .running, !run.resuming, let types = run.timer?.laps, types.count >= 2,
            let open = run.state.open, open.kind == .lap, let key = open.lapType
        else { return false }
        return types.contains { $0.key == key }
    }

    private var types: [TopicTimer.LapType] { run.timer?.laps ?? [] }
    private var current: String? { asked ?? run.state.open?.lapType }

    var body: some View {
        let label = types.first { $0.key == current }?.label ?? ""
        VStack(spacing: 6) {
            Text(label)
                .font(.qr(.sansSemiBold, size: 34, relativeTo: .title))
                .foregroundStyle(pressed ? theme.onTint : Color.qr.ink)
            Text(hint)
                .font(.qr(.footnote))
                .foregroundStyle(pressed ? theme.onTint.opacity(0.85) : Color.qr.inkSoft)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190)
        .background(
            pressed ? theme.tint : theme.tintSoft, in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(theme.tint.opacity(0.6), lineWidth: pressed ? 0 : 2)
        }
        .scaleEffect(pressed ? 0.98 : 1)
        .animation(.snappy(duration: 0.15), value: pressed)
        .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .updating($down) { _, down, _ in down = true }
                .onChanged { value in
                    if !pressed {
                        pressed = true
                        if let first = types.first { go(to: first.key, slide: false) }
                    }
                    let dx = value.translation.width
                    if dx > Self.slide, types.count > 2 { go(to: types[1].key, slide: true) }
                    if dx < -Self.slide, types.count > 3 { go(to: types[2].key, slide: true) }
                }
                .onEnded { _ in lift() }
        )
        .onChange(of: down) { _, down in
            if !down { lift() }
        }
        .onDisappear { pressed = false }
        .sensoryFeedback(.impact(weight: .medium), trigger: stages)
        .accessibilityHidden(true)
        .accessibilityIdentifier("run.holdPad")
    }

    /// "Hold: Inhale · slide right: Hold · lift: Rest".
    private var hint: String {
        guard let first = types.first, let last = types.last else { return "" }
        var parts = ["Press and hold: \(first.label)"]
        if types.count > 2 { parts.append("slide right: \(types[1].label)") }
        if types.count > 3 { parts.append("slide left: \(types[2].label)") }
        parts.append("lift: \(last.label)")
        return parts.joined(separator: " · ")
    }

    /// The finger left the pad, or the gesture was cancelled: the last stage, once.
    private func lift() {
        guard pressed else { return }
        if let last = types.last { go(to: last.key, slide: false) }
        pressed = false
    }

    /// Moves to the lap type `key`. A slide only moves forward: back to an earlier stage does
    /// nothing. The press's first stage and the lift always count. The laps to send are counted
    /// when the write runs, after the ones before it, against the run as the store has it then
    /// (not as this view last drew it): a press straight after a lift, a failed write or a tap
    /// from another surface can't leave the pad counting from the wrong stage. A run that has
    /// paused, stopped or moved to a step by then gets nothing.
    private func go(to key: String, slide: Bool) {
        let keys = types.map(\.key)
        guard keys.contains(key), key != current else { return }
        if slide, let from = current.flatMap(keys.firstIndex(of:)), let to = keys.firstIndex(of: key), to < from {
            return
        }
        asked = key
        stages += 1
        let (previous, actions, store) = (chain, environment.runActions, environment.session?.store)
        let (runId, shown) = (UUID(uuidString: run.id), run)
        chain = Task {
            await previous?.value
            // The store's copy; the view's when the run isn't there by that id.
            var latest = shown
            if let runId, let fresh = try? await store?.runs.localRun(id: runId) { latest = fresh }
            if Self.offered(latest),
                let count = RunPresentation.lapsToReach(key, from: latest.state.open?.lapType, timer: latest.timer)
            {
                await actions.padLaps(count, run: latest)
            }
            // The store has the laps now (or they failed): the view says where the run is again.
            if !pressed, asked == key { asked = nil }
        }
    }
}

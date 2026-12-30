import OSLog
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
/// press. The Lap button stays, and does for VoiceOver what the pad does; the pad itself is one
/// element that takes touches directly.
///
/// The pad is there before the run too (a topic with lap types and no steps): the first press
/// starts the run, so its first lap begins under the finger, not at a Start tap some time before.
/// It is one view from idle to open, so the press that starts the run carries on into it.
struct HoldPad: View {
    let topic: Topic
    /// The topic's open run; nil before one starts.
    let run: LocalRun?
    /// True while a finger is on the pad: the screen stops scrolling under it.
    @Binding var pressed: Bool
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.topicTheme) private var theme
    /// The lap type the pad has asked for last, ahead of the view catching up; nil once it has.
    @State private var asked: String?
    /// The pad's writes, one after the other. Each gives the id of the run its press is bound
    /// to, for the slides and the lift that follow; nil when the press has no run.
    @State private var chain: Task<String?, Never>?
    @State private var stages = 0
    /// True while the gesture lasts; SwiftUI resets it when the system cancels the gesture too (an
    /// alert, a call), which `onEnded` never hears of.
    @GestureState private var down = false

    /// How far a slide goes before it counts.
    private static let slide: CGFloat = 64

    /// Whether the run screen shows the pad: for an open run, `offered(_:)`; with no run, a topic
    /// that isn't archived and whose timer has at least two lap types and no steps (a start then
    /// opens the first lap type). Not for a finishing run.
    static func offered(topic: Topic, run: LocalRun?) -> Bool {
        if let run { return run.isOpen && offered(run) }
        guard topic.status != .archived, let timer = topic.timer else { return false }
        return timer.steps.isEmpty && timer.laps.count >= 2
    }

    /// Whether `run` can use the pad: running, with at least two lap types and a typed lap open.
    static func offered(_ run: LocalRun) -> Bool {
        guard run.status == .running, !run.resuming, let types = run.timer?.laps, types.count >= 2,
            let open = run.state.open, open.kind == .lap, let key = open.lapType
        else { return false }
        return types.contains { $0.key == key }
    }

    private var types: [TopicTimer.LapType] { (run?.timer ?? topic.timer)?.laps ?? [] }
    private var current: String? { asked ?? run?.state.open?.lapType }

    var body: some View {
        // Before the run: what the press will start.
        let label = types.first { $0.key == current }?.label ?? types.first?.label ?? ""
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
                        if let first = types.first { go(to: first.key, slide: false, starts: true) }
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
        // One element that takes touches itself; VoiceOver's own taps go to the Lap button.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold pad, \(label)")
        .accessibilityHint(hint)
        // VoiceOver passes touches through only after a deliberate activation, so exploring the
        // screen can't start a run or record a lap.
        .accessibilityDirectTouch(true, options: .requiresActivation)
        .accessibilityIdentifier("run.holdPad")
    }

    /// "Hold: Inhale · slide right: Hold · lift: Rest".
    private var hint: String {
        guard let first = types.first, let last = types.last else { return "" }
        var parts = [run == nil ? "Press and hold to start: \(first.label)" : "Press and hold: \(first.label)"]
        if types.count > 2 { parts.append("slide right: \(types[1].label)") }
        if types.count > 3 { parts.append("slide left: \(types[2].label)") }
        parts.append("lift: \(last.label)")
        // Three types leave the left slide free: say how to get it ("Exhale").
        let more = types.count == 3 ? "\nAdd a lap type before \(last.label) to slide left for it." : ""
        return parts.joined(separator: " · ") + more
    }

    /// The finger left the pad, or the gesture was cancelled: the last stage, once.
    private func lift() {
        guard pressed else { return }
        if let last = types.last { go(to: last.key, slide: false) }
        pressed = false
    }

    /// Moves to the lap type `key`. A slide only moves forward: back to an earlier stage does
    /// nothing. The press's first stage and the lift always count.
    ///
    /// **One press, one run.** The press binds the gesture to a run: the one the pad showed, or,
    /// on an idle pad only, the one it starts. Its slides and its lift go to that run by id and to
    /// no other, so a run that another device stopped, or a new one it started, is never advanced
    /// by this gesture. A press whose start failed or was cooled down, or whose store read failed,
    /// has no run, and the rest of the gesture writes nothing.
    ///
    /// The laps to send are counted when the write runs, after the ones before it, against that
    /// run as the store has it then (not as this view last drew it): a press straight after a
    /// lift, a failed write or a tap from another surface can't leave the pad counting from the
    /// wrong stage. A run that has paused, stopped or moved to a step by then gets nothing.
    private func go(to key: String, slide: Bool, starts: Bool = false) {
        let keys = types.map(\.key)
        guard keys.contains(key) else { return }
        if !starts {
            // A slide or a lift: nothing to do where the pad already is, or before any run.
            guard let current, key != current else { return }
            if slide, let from = keys.firstIndex(of: current), let to = keys.firstIndex(of: key), to < from {
                return
            }
        }
        // run-epic.md §3.1. Not a press on the lap type already open: it writes nothing.
        if !(starts && run != nil && key == current) { RunActions.padTouched() }
        asked = key
        stages += 1
        let (previous, actions, store) = (chain, environment.runActions, environment.session?.store)
        let (shown, ref, version) = (
            run?.id, TopicRef(id: topic.id, slug: topic.slug, name: topic.name), topic.currentVersion
        )
        chain = Task {
            let earlier = await previous?.value
            var bound: String?
            if !starts {
                bound = earlier
            } else if let shown {
                bound = shown
            } else {
                // An idle pad: this press starts the run. Nil when it failed or was cooled down.
                bound = await actions.start(topic: ref, version: version)?.runId
            }
            if let bound { await Self.reach(key, runId: bound, actions: actions, store: store) }
            // The store has the writes now (or they failed): the view says where the run is again.
            if !pressed, asked == key { asked = nil }
            return bound
        }
    }

    /// Sends the laps that take the run `runId` to the lap type `key`, if the store still has it
    /// open and running. A failed read is logged and writes nothing.
    private static func reach(_ key: String, runId: String, actions: RunActions, store: LocalStore?) async {
        guard let store, let id = UUID(uuidString: runId) else { return }
        do {
            guard let latest = try await store.runs.localRun(id: id), latest.isOpen, offered(latest),
                let count = RunPresentation.lapsToReach(key, from: latest.state.open?.lapType, timer: latest.timer)
            else { return }
            await actions.padLaps(count, run: latest)
        } catch {
            log.error("hold pad: reading the run failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static let log = Logger(subsystem: "com.bahumia.quickr", category: "hold-pad")
}

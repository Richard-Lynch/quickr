import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// The hold pad (run-epic.md §2.9): one press records a whole cycle of a run whose laps are typed.
/// Press opens the first lap type ("Inhale"); still holding, each slide past the ring, in any
/// direction, opens the next ("Hold", then "Exhale"); the lift opens the last ("Rest"), from any
/// stage. Each stage reached is one lap that names its type; a stage passed over records nothing.
///
/// - **Shape.** A circle at rest. On a press it shrinks to a ring round the finger; the ring is
///   the swap line, and re-centres on the finger after each swap.
/// - **The lift's grace window.** Rest is written at the lift. For 5 s the ring grows back as a
///   countdown, and a press resumes the stage the finger left, with no Rest and no pause (the
///   Rest lap is removed). "New Inhale" ends the window and starts the next cycle.
/// - **A wrong slide** shows "Undo Hold" for 5 s: a remove of that lap.
///
/// The gesture is `HoldPadModel`; the writes go through `HoldPadWriter` (`RunActions.pad`, no
/// button cooldown). The pad is there before the run too: the first press starts it. It is one
/// element for VoiceOver, with an action per lap type that opens it by name.
struct HoldPad: View {
    let topic: Topic
    /// The topic's open run; nil before one starts.
    let run: LocalRun?
    /// True while a finger is on the pad: the screen stops scrolling under it.
    @Binding var pressed: Bool
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.topicTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @QuickrReduceMotion private var reduceMotion
    @AppStorage(RhythmTrack.settingKey) private var rhythm = false
    @State private var model = HoldPadModel(types: [])
    @State private var writer = HoldPadWriter()
    /// "That wasn't saved", for a few seconds after a failed write.
    @State private var notSaved = false
    @State private var samples: [RhythmTrack.Sample] = []
    /// VoiceOver's actions name their laps with tokens of their own, below the model's.
    @State private var actionToken = -1
    /// True while the gesture lasts; SwiftUI resets it when the system cancels the gesture too (an
    /// alert, a call), which `onEnded` never hears of.
    @GestureState private var down = false

    /// The pad's height, and so the circle's diameter at rest.
    private static let height: CGFloat = 280
    private static let ring = CGFloat(HoldPadModel.slowRadius * 2)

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

    /// A stage's colour, by its position. A stand-in until the shared lap palette (run-epic.md
    /// §1.8) is generated for iOS; white text reads on each.
    static func colour(stage: Int) -> Color {
        let hues = [0.58, 0.76, 0.45, 0.07, 0.92, 0.33, 0.66, 0.13]
        return Color(hue: hues[stage % hues.count], saturation: 0.6, brightness: 0.72)
    }

    private var types: [TopicTimer.LapType] { (run?.timer ?? topic.timer)?.laps ?? [] }
    private var ref: TopicRef { TopicRef(id: topic.id, slug: topic.slug, name: topic.name) }
    private var serverNow: Int { serverMs(Date()) }
    private func serverMs(_ date: Date) -> Int { RunInstant.milliseconds(date) + environment.runTicker.offsetMs }
    private func label(_ stage: Int) -> String { types.indices.contains(stage) ? types[stage].label : "" }

    /// What the run has open, or what a press will start.
    private var restLabel: String {
        types.first { $0.key == run?.state.open?.lapType }?.label ?? types.first?.label ?? ""
    }

    var body: some View {
        VStack(spacing: 8) {
            if rhythm { RhythmTrack(samples: samples) }
            pad
            chips
        }
        .onChange(of: down) { _, down in
            if !down { lift() }
        }
        .onChange(of: scenePhase) { _, phase in
            // The window ends when the app leaves the foreground: Rest stands.
            if phase != .active { model.endWindow() }
        }
        .onChange(of: run?.state.open?.eventId) { _, open in
            // Another device (or a button) wrote to the run inside the window: Rest stands.
            if let token = model.graceToken, let rest = writer.ids[token], open != rest { model.endWindow() }
        }
        .onChange(of: writer.failures) { _, _ in
            model.reset()
            notSaved = true
        }
        .task(id: model.deadline) {
            // The window and the Undo chip end by themselves.
            guard let deadline = model.deadline else { return }
            try? await Task.sleep(for: .milliseconds(max(0, deadline - serverNow) + 20))
            if !Task.isCancelled { model.tick(serverNow) }
        }
        .task(id: notSaved) {
            guard notSaved else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notSaved = false }
        }
        .task(id: pressed && rhythm) {
            guard pressed, rhythm else { return }
            while !Task.isCancelled {
                let sample = RhythmTrack.Sample(at: Date(), intensity: model.intensity, stage: model.stage ?? 0)
                samples = RhythmTrack.appending(sample, to: samples)
                try? await Task.sleep(for: RhythmTrack.interval)
            }
        }
        .onDisappear { pressed = false }
        .sensoryFeedback(.impact(weight: .medium), trigger: model.stageCount)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.7), trigger: model.liftCount)
    }

    // MARK: - The pad

    private var pad: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // The finger is tracked on the screen, not in the pad: the press that starts a run
            // changes the header above, and the pad moves under a finger that didn't.
            let origin = geometry.frame(in: .global).origin
            // Redrawn every frame inside the window (once a second with Reduce Motion): the
            // countdown. Paused otherwise.
            TimelineView(.animation(minimumInterval: reduceMotion ? 1 : nil, paused: model.graceToken == nil)) { context in
                disc(size: size, origin: origin, now: serverMs(context.date))
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($down) { _, down, _ in down = true }
                    .onChanged { value in touch(value.location) }
                    .onEnded { _ in lift() }
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        // One element that takes touches itself. Its actions open a lap type by name.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold pad, \(model.stage.map(label) ?? restLabel)")
        .accessibilityValue(spokenState)
        .accessibilityHint(hint)
        .accessibilityActions {
            ForEach(types, id: \.key) { type in
                Button(type.label) { open(type.key) }
            }
        }
        // VoiceOver passes touches through only after a deliberate activation, so exploring the
        // screen can't start a run or record a lap.
        .accessibilityDirectTouch(true, options: .requiresActivation)
        .accessibilityIdentifier("run.holdPad")
    }

    /// The circle, the ring or the countdown, and its words.
    @ViewBuilder
    private func disc(size: CGSize, origin: CGPoint, now: Int) -> some View {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let full = min(size.width, size.height)
        let shape = shape(full: full, middle: middle, origin: origin, now: now)
        ZStack {
            Circle()
                .fill(shape.fill)
                .overlay { Circle().strokeBorder(theme.tint.opacity(0.6), lineWidth: model.stage == nil ? 2 : 0) }
                .frame(width: shape.diameter, height: shape.diameter)
                .position(shape.centre)
            switch model.phase {
            case .rest:
                VStack(spacing: 6) {
                    Text(restLabel)
                        .font(.qr(.sansSemiBold, size: 34, relativeTo: .title))
                        .foregroundStyle(Color.qr.ink)
                    Text(hint)
                        .font(.qr(.footnote))
                        .foregroundStyle(Color.qr.inkSoft)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 36)
                .frame(width: full)
                .position(middle)
            case .pressed(let stage):
                Text(label(stage))
                    .font(.qr(.sansSemiBold, size: 24, relativeTo: .title2))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .frame(width: Self.ring - 16)
                    .position(shape.centre)
                // The next stage, outside the ring: any direction opens it (or the lift does).
                let next = types.first { $0.key == model.nextType }?.label ?? ""
                let words = model.nextType == types.last?.key ? "lift: \(next)" : next
                ForEach([-1.0, 1.0], id: \.self) { side in
                    Text(words)
                        .font(.qr(.footnote))
                        .foregroundStyle(Color.qr.inkSoft)
                        .position(x: shape.centre.x, y: shape.centre.y + side * (Self.ring / 2 + 16))
                }
            case .grace(let stage, _, _):
                VStack(spacing: 4) {
                    Text("Press to continue \(label(stage))")
                        .font(.qr(.sansSemiBold, size: 17, relativeTo: .headline))
                        .multilineTextAlignment(.center)
                    if reduceMotion {
                        Text("\(secondsLeft(now))")
                            .font(.qr(.sansSemiBold, size: 28, relativeTo: .title))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.white)
                .frame(width: Self.ring - 12)
                .position(middle)
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: model.stage)
        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: model.isPressed)
    }

    private func secondsLeft(_ now: Int) -> Int { ((model.graceLeft(at: now) ?? 0) + 999) / 1000 }

    private func shape(
        full: CGFloat, middle: CGPoint, origin: CGPoint, now: Int
    ) -> (diameter: CGFloat, centre: CGPoint, fill: Color) {
        switch model.phase {
        case .rest:
            return (full, middle, theme.tintSoft)
        case .pressed(let stage):
            let centre = model.centre.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) } ?? middle
            return (Self.ring, centre, Self.colour(stage: stage))
        case .grace(let stage, _, _):
            // Grows back over the window; with Reduce Motion, in one step a second.
            let left = reduceMotion ? secondsLeft(now) * 1000 : model.graceLeft(at: now) ?? 0
            let share = 1 - CGFloat(left) / CGFloat(HoldPadModel.graceMs)
            return (Self.ring + (full - Self.ring) * min(1, max(0, share)), middle, Self.colour(stage: stage))
        }
    }

    /// "New Inhale" inside the window, "Undo Hold" after a slide, "That wasn't saved".
    private var chips: some View {
        HStack(spacing: 12) {
            if model.graceToken != nil, let first = types.first {
                Button("New \(first.label)") { send(model.newCycle(time: serverNow)) }
                    .accessibilityIdentifier("run.holdPad.newCycle")
            }
            if let undo = model.undo {
                Button("Undo \(label(undo.stage))") { send(model.undoSlide(time: serverNow)) }
                    .accessibilityIdentifier("run.holdPad.undo")
            }
            if notSaved {
                Text("That wasn’t saved")
                    .font(.qr(.footnote))
                    .foregroundStyle(Color.qr.inkSoft)
                    .accessibilityIdentifier("run.holdPad.notSaved")
            }
        }
        .buttonStyle(.bordered)
        .font(.qr(.footnote))
        .frame(maxWidth: .infinity, minHeight: 36)
    }

    /// "Press and hold: Inhale · slide: Hold, Exhale · lift: Rest".
    private var hint: String {
        guard let first = types.first, let last = types.last else { return "" }
        var parts = [run == nil ? "Press and hold to start: \(first.label)" : "Press and hold: \(first.label)"]
        let slides = types.dropFirst().dropLast().map(\.label)
        if !slides.isEmpty { parts.append("slide: \(slides.joined(separator: ", "))") }
        parts.append("lift: \(last.label)")
        return parts.joined(separator: " · ")
    }

    private var spokenState: String {
        switch model.phase {
        case .rest: ""
        case .pressed(let stage): "Holding \(label(stage))"
        case .grace(let stage, _, _): "Press to continue \(label(stage))"
        }
    }

    // MARK: - The gesture

    /// A finger came down, or moved; `location` is on the screen.
    private func touch(_ location: CGPoint) {
        let point = HoldPadModel.Point(x: location.x, y: location.y)
        if model.isPressed {
            send(model.move(to: point, time: serverNow))
            return
        }
        // After a failed write the model is back at rest with the finger still down: that touch
        // does nothing more.
        guard !pressed else { return }
        let keys = types.map(\.key)
        if model.types != keys { model = HoldPadModel(types: keys) }
        pressed = true
        notSaved = false
        let open = run.flatMap { $0.isOpen ? $0 : nil }
        // A re-press inside the window stays with the lift's run; any other press binds anew.
        model.tick(serverNow)
        if model.graceToken == nil { writer.press(run: open?.id) }
        send(model.press(at: point, time: serverNow, open: open?.state.open?.lapType))
    }

    /// The finger left the pad, or the gesture was cancelled: the last type, once.
    private func lift() {
        guard pressed else { return }
        pressed = false
        send(model.lift(time: serverNow))
    }

    /// A VoiceOver action: the lap type `key`, by name (on an idle topic, the start first).
    private func open(_ key: String) {
        let open = run.flatMap { $0.isOpen ? $0 : nil }
        model.endWindow()
        writer.press(run: open?.id)
        var events: [HoldPadModel.Event] = open == nil ? [.start] : []
        if open != nil || key != types.first?.key {
            events.append(.lap(lapType: key, at: serverNow, token: actionToken))
            actionToken -= 1
        }
        send(events)
    }

    private func send(_ events: [HoldPadModel.Event]) {
        guard !events.isEmpty else { return }
        writer.send(
            events, topic: ref, actions: environment.runActions,
            reader: (environment.session?.store).map { HoldPadWriter.Reader(store: $0) })
    }
}

import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// How a lap-typed run takes input (run-epic.md §2.9): the hold pad, or the buttons alone.
enum RunInputMode: String, CaseIterable {
    case pad
    case buttons

    var label: String { self == .pad ? "Pad" : "Buttons" }

    /// Where a topic's mode is remembered, on this device.
    static func key(_ topicId: UUID) -> String { "run.inputMode.\(topicId.wireString)" }

    /// The stored choice; without one, Pad, or Buttons with VoiceOver on.
    static func resolve(stored: String, voiceOver: Bool) -> RunInputMode {
        RunInputMode(rawValue: stored) ?? (voiceOver ? .buttons : .pad)
    }
}

/// The run screen's input block (run-epic.md §2.1, block 3) where the hold pad is offered: the
/// Pad or Buttons switch, remembered per topic, and the pad in Pad mode. The run's buttons are the
/// screen's own, below it in both modes.
struct RunInputArea: View {
    let topic: Topic
    /// The topic's open run; nil before one starts.
    let run: LocalRun?
    /// True while a finger is on the pad: the screen stops scrolling under it.
    @Binding var padPressed: Bool
    @AppStorage private var stored: String
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    init(topic: Topic, run: LocalRun?, padPressed: Binding<Bool>) {
        self.topic = topic
        self.run = run
        _padPressed = padPressed
        _stored = AppStorage(wrappedValue: "", RunInputMode.key(topic.id))
    }

    private var mode: RunInputMode { RunInputMode.resolve(stored: stored, voiceOver: voiceOver) }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Input", selection: Binding(get: { mode }, set: { stored = $0.rawValue })) {
                ForEach(RunInputMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("run.inputMode")
            if mode == .pad {
                HoldPad(topic: topic, run: run, pressed: $padPressed)
            }
        }
    }
}

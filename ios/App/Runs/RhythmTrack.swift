import QuickrCore
import QuickrUI
import SwiftUI

/// The rhythm track, a prototype (run-epic.md §2.10): while the hold pad is pressed, the finger's
/// distance from the ring's centre (0 to 1 of the ring's radius) is sampled ten times a second as
/// "intensity" and drawn as a scrolling line over the last 30 s, coloured by stage. Nothing is
/// stored, synced or sent: the samples die with the screen. Shown only with the setting on.
struct RhythmTrack: View {
    /// The setting "Rhythm track (prototype)", in the standard defaults.
    static let settingKey = "debug.rhythmTrack"
    static let window: TimeInterval = 30
    static let interval: Duration = .milliseconds(100)

    struct Sample: Hashable {
        var at: Date
        var intensity: Double
        var stage: Int
    }

    let samples: [Sample]

    /// `samples` with one more, and without those older than the window.
    static func appending(_ sample: Sample, to samples: [Sample]) -> [Sample] {
        (samples + [sample]).filter { sample.at.timeIntervalSince($0.at) <= window }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            Canvas { canvas, size in
                let x = { (at: Date) in size.width * (1 - context.date.timeIntervalSince(at) / Self.window) }
                let y = { (intensity: Double) in (size.height - 4) * (1 - intensity) + 2 }
                for (a, b) in zip(samples, samples.dropFirst()) where b.at.timeIntervalSince(a.at) < 0.5 {
                    var line = Path()
                    line.move(to: CGPoint(x: x(a.at), y: y(a.intensity)))
                    line.addLine(to: CGPoint(x: x(b.at), y: y(b.intensity)))
                    canvas.stroke(line, with: .color(HoldPad.colour(stage: b.stage)), lineWidth: 2)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(Color.qr.inkSoft.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rhythm track (prototype)")
        .accessibilityIdentifier("run.rhythmTrack")
    }
}

/// The setting's switch, for the Settings screen.
struct RhythmTrackSetting: View {
    @AppStorage(RhythmTrack.settingKey) private var on = false

    var body: some View {
        Section {
            Toggle("Rhythm track (prototype)", isOn: $on)
                .font(.qr(.body))
                .accessibilityIdentifier("settings.rhythmTrack")
        } header: {
            Text("Debug")
        } footer: {
            Text("Draws how far the finger moves inside the hold pad’s ring. Nothing is saved.")
        }
    }
}

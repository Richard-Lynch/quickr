import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// The run's time so far per lap type, live ("Inhale 1:12"), each against its target when this
/// iPhone has one ("of 2:00", with a bar that fills). A tap on a type sets or clears its target
/// (`LapTargets`).
struct LapSumsRow: View {
    let sums: [RunLapSum]
    let topicId: UUID
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.topicTheme) private var theme
    @State private var editing: RunLapSum?
    @State private var draft = ""

    var body: some View {
        if !sums.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(sums) { sum in
                    Button {
                        let target = environment.lapTargets.ms(topicId: topicId, lapType: sum.key)
                        draft = target.map(DurationFormat.format) ?? ""
                        editing = sum
                    } label: {
                        cell(sum, target: environment.lapTargets.ms(topicId: topicId, lapType: sum.key))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Sets a target")
                    .accessibilityIdentifier("run.sum.\(sum.key)")
                }
            }
            .alert("Target for \(editing?.label ?? "")", isPresented: isEditing) {
                TextField("2:00", text: $draft)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityIdentifier("run.sum.target")
                Button("Save") { save() }.disabled(Self.parse(draft) == nil)
                Button("No target", role: .destructive) { clear() }
                Button("Cancel", role: .cancel) { editing = nil }
            } message: {
                Text("Total time in this lap type for one run, as minutes:seconds.")
            }
        }
    }

    private var isEditing: Binding<Bool> {
        Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })
    }

    private func cell(_ sum: RunLapSum, target: Int?) -> some View {
        let reached = target.map { sum.ms >= $0 } ?? false
        return VStack(alignment: .leading, spacing: 4) {
            Text(sum.label)
                .font(.qr(.caption))
                .fontWeight(sum.isCurrent ? .semibold : nil)
                .foregroundStyle(sum.isCurrent ? Color.qr.ink : .qr.inkSoft)
                .lineLimit(1)
            RunDuration(ms: sum.ms, font: .qr(.sansSemiBold, size: 22, relativeTo: .title3), ticking: sum.isCurrent)
                .foregroundStyle(reached ? Color.qr.ok : .qr.ink)
            if let target {
                ProgressView(value: min(1, Double(sum.ms) / Double(target)))
                    .tint(reached ? Color.qr.ok : theme.tint)
                    .accessibilityHidden(true)
                Text("of \(DurationFormat.format(target))")
                    .font(.qr(.caption))
                    .monospacedDigit()
                    .foregroundStyle(.qr.muted)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(sum.isCurrent ? theme.tintSoft : Color.qr.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(sum.isCurrent ? theme.tint : Color.qr.line, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func save() {
        guard let editing else { return }
        if let ms = Self.parse(draft) { environment.lapTargets.set(ms, topicId: topicId, lapType: editing.key) }
        self.editing = nil
    }

    private func clear() {
        guard let editing else { return }
        environment.lapTargets.set(nil, topicId: topicId, lapType: editing.key)
        self.editing = nil
    }

    /// "2:00", "1:02:03" or "90" (seconds) as milliseconds; nil when it isn't a positive time of at
    /// most a day, or a part after the first is 60 or more ("1:90").
    static func parse(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var seconds = 0
        for (index, part) in parts.enumerated() {
            guard let n = Int(part), n >= 0, n <= 86_400, index == 0 || n < 60 else { return nil }
            seconds = seconds * 60 + n
        }
        return (1...86_400).contains(seconds) ? seconds * 1000 : nil
    }
}

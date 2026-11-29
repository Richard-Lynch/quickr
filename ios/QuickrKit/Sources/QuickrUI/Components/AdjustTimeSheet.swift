import Foundation
import QuickrCore

/// The adjust-time sheet's model (lap-move.md §4.1), shared by "Lap earlier…" (Phase A) and,
/// later, Move (Phase B); the PWA's `AdjustTimeSheet.tsx` is its twin. Pure, so the host tests
/// pin it (`AdjustTimeModelTests`).
///
/// - `anchor` (the stamp a plain tap would get for a new tap, or the boundary's instant for a
///   move) and `range` are frozen when the sheet opens: the sheet doesn't tick, so the value
///   under the finger never drifts. The value starts at the anchor (clamped into the range), and
///   Confirm is disabled there.
/// - A chip that would leave the range is disabled (Decision D4); the fine stepper and the
///   scrubber clamp to the range. The scrubber works in whole seconds from the anchor.
/// - `changed(range:)` is the confirm's re-check failing (§2.2): the recomputed range (never past
///   the anchor), the value clamped into it, and a note; an empty range leaves only Cancel.
public struct AdjustTimeModel: Sendable, Hashable {
    /// Why the sheet shows a note under the readout.
    public enum Note: Sendable, Hashable {
        /// The re-check on confirm failed: "Something changed on this run. Pick the time again."
        case changed
        /// The recomputed range is empty: "Nothing to backdate now." (only Cancel is enabled).
        case empty

        public var text: String {
            switch self {
            case .changed: "Something changed on this run. Pick the time again."
            case .empty: "Nothing to backdate now."
            }
        }
    }

    /// The live "…earlier" chips (Decision D4), signed seconds, in display order.
    public static let earlierSteps = [-300, -60, -30, -10, -5]

    public let anchor: Int
    /// The allowed instants (epoch ms, inclusive); nil when nothing can be picked.
    public private(set) var range: ClosedRange<Int>?
    public private(set) var value: Int
    public let steps: [Int]
    public private(set) var note: Note?

    public init(anchor: Int, range: ClosedRange<Int>?, steps: [Int] = AdjustTimeModel.earlierSteps) {
        self.anchor = anchor
        self.range = range
        self.steps = steps
        self.value = range.map { Self.clamp(anchor, $0) } ?? anchor
    }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }

    /// Moves the value to `value`, clamped into the range.
    public mutating func set(_ value: Int) {
        guard let range else { return }
        self.value = Self.clamp(value, range)
    }

    // MARK: Chips and the fine stepper

    /// A chip of `seconds` is enabled while the value it leads to is in the range.
    public func canStep(_ seconds: Int) -> Bool {
        guard let range else { return false }
        return range.contains(value + seconds * 1000)
    }

    public mutating func step(_ seconds: Int) {
        guard canStep(seconds) else { return }
        set(value + seconds * 1000)
    }

    /// −1 s: while the value is above the range's bottom (then clamps to it).
    public var canStepBack: Bool { range.map { value > $0.lowerBound } ?? false }
    /// +1 s: while the value is below the range's top.
    public var canStepForward: Bool { range.map { value < $0.upperBound } ?? false }

    public mutating func stepBack() { if canStepBack { set(value - 1000) } }
    public mutating func stepForward() { if canStepForward { set(value + 1000) } }

    // MARK: The scrubber (whole seconds from the anchor; negative is earlier)

    public var scrubberBounds: ClosedRange<Int> {
        guard let range else { return 0...0 }
        let lo = Int((Double(range.lowerBound - anchor) / 1000).rounded(.up))
        let hi = Int((Double(range.upperBound - anchor) / 1000).rounded(.down))
        return lo <= hi ? lo...hi : lo...lo
    }

    public var scrubberPosition: Int {
        let bounds = scrubberBounds
        let seconds = Int((Double(value - anchor) / 1000).rounded())
        return min(bounds.upperBound, max(bounds.lowerBound, seconds))
    }

    public mutating func scrub(to seconds: Int) { set(anchor + seconds * 1000) }

    // MARK: Confirm

    /// Confirm is enabled away from the anchor, with a range to pick in.
    public var canConfirm: Bool {
        guard let range else { return false }
        return value != anchor && range.contains(value)
    }

    /// The re-check on confirm failed (§2.2): the recomputed range, never past the anchor (the
    /// sheet's "now"), the value clamped into it; "Nothing to backdate now." when it's empty.
    public mutating func changed(range recomputed: ClosedRange<Int>?) {
        if let recomputed, recomputed.lowerBound <= min(recomputed.upperBound, anchor) {
            let range = recomputed.lowerBound...min(recomputed.upperBound, anchor)
            self.range = range
            value = Self.clamp(value, range)
            note = .changed
        } else {
            range = nil
            note = .empty
        }
    }

    // MARK: Text

    /// The readout: "30 s ago · 14:02:31" (relative to the anchor, then the clock time).
    public func readout(timeZone: TimeZone = .current) -> String {
        "\(Self.ago(anchor - value)) · \(Self.clock(value, timeZone: timeZone))"
    }

    /// VoiceOver's value for the scrubber: "30 seconds ago, 14:02:31".
    public func spokenReadout(timeZone: TimeZone = .current) -> String {
        "\(Self.spokenAgo(anchor - value)), \(Self.clock(value, timeZone: timeZone))"
    }

    /// Confirm's label: "Lap 0:30 ago".
    public func confirmTitle(verb: String) -> String { "\(verb) \(DurationFormat.format(anchor - value)) ago" }

    /// "30 s ago", "1 min 30 s ago", "5 min ago"; "Now" at 0.
    public static func ago(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        if total == 0 { return "Now" }
        let (m, s) = total.quotientAndRemainder(dividingBy: 60)
        if m == 0 { return "\(s) s ago" }
        return s == 0 ? "\(m) min ago" : "\(m) min \(s) s ago"
    }

    /// "30 seconds ago", "1 minute 30 seconds ago"; "now" at 0.
    public static func spokenAgo(_ ms: Int) -> String {
        let total = max(0, ms) / 1000
        if total == 0 { return "now" }
        let (m, s) = total.quotientAndRemainder(dividingBy: 60)
        let parts = [m > 0 ? plural(m, "minute") : nil, s > 0 ? plural(s, "second") : nil].compactMap { $0 }
        return "\(parts.joined(separator: " ")) ago"
    }

    /// A chip's text: "−5 s", "−1 min", "+10 s".
    public static func stepText(_ seconds: Int) -> String {
        let n = abs(seconds)
        return "\(seconds < 0 ? "−" : "+")\(n % 60 == 0 ? "\(n / 60) min" : "\(n) s")"
    }

    /// A chip's full label (§4.1 accessibility): "5 seconds earlier", "1 minute later".
    public static func stepLabel(_ seconds: Int) -> String {
        let n = abs(seconds)
        let amount = n % 60 == 0 ? plural(n / 60, "minute") : plural(n, "second")
        return "\(amount) \(seconds < 0 ? "earlier" : "later")"
    }

    /// A chip's accessibility id suffix: "-30", "+10" (`adjustTime.step.-30`).
    public static func stepId(_ seconds: Int) -> String { "\(seconds < 0 ? "-" : "+")\(abs(seconds))" }

    /// A clock time with seconds, 24-hour: "14:02:31".
    public static func clock(_ ms: Int, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let c = calendar.dateComponents([.hour, .minute, .second], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        return "\(two(c.hour)):\(two(c.minute)):\(two(c.second))"
    }

    private static func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
}

#if os(iOS)
import SwiftUI

/// What a confirm came to: the caller's re-check (lap-move.md §2.2).
public enum AdjustTimeOutcome: Sendable, Hashable {
    /// Sent: the caller closes the sheet.
    case done
    /// The run is no longer open: the caller closes the sheet (the run screen shows why).
    case closed
    /// The check failed: pick again within `range` (nil: nothing can be picked).
    case changed(range: ClosedRange<Int>?)
    /// Not sent for another reason (the write failed): the sheet stays as it was.
    case failed
}

/// The adjust-time sheet (lap-move.md §4.1): the title and what the tap opens, a readout ("30 s
/// ago · 14:02:31"), a preview line, step chips (wrapping at accessibility sizes), a ±1 s fine
/// stepper around a 1 s scrubber (adjustable with VoiceOver, haptic ticks every 10 s), then
/// Cancel and Confirm. Present it in a `.sheet`; it frames itself (`adjustTime`).
public struct AdjustTimeSheet: View {
    let title: String
    let subtitle: String?
    let verb: String
    let preview: (Int) -> String
    let onConfirm: (Int) async -> AdjustTimeOutcome
    let onCancel: () -> Void
    @State private var model: AdjustTimeModel
    @State private var busy = false
    @Environment(\.dynamicTypeSize) private var typeSize

    /// - Parameters:
    ///   - verb: Confirm's verb ("Lap" → "Lap 0:30 ago").
    ///   - preview: the preview line for a value.
    ///   - onConfirm: re-checks and sends the value; `.done` and `.closed` are the caller's to
    ///     close.
    public init(
        title: String, subtitle: String?, anchor: Int, range: ClosedRange<Int>?,
        steps: [Int] = AdjustTimeModel.earlierSteps, verb: String, preview: @escaping (Int) -> String,
        onConfirm: @escaping (Int) async -> AdjustTimeOutcome, onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.verb = verb
        self.preview = preview
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _model = State(initialValue: AdjustTimeModel(anchor: anchor, range: range, steps: steps))
    }

    private var off: Bool { busy || model.range == nil }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                VStack(spacing: 6) {
                    Text(model.readout())
                        .font(.qr(.monoSemiBold, size: 24, relativeTo: .title2))
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("adjustTime.value")
                    Text(preview(model.value))
                        .font(.qr(.subheadline))
                        .foregroundStyle(.qr.muted)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("adjustTime.preview")
                }
                .frame(maxWidth: .infinity)
                if let note = model.note {
                    Text(note.text)
                        .font(.qr(.subheadline))
                        .foregroundStyle(QuickrTone.warn.foreground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.qr.warnSoft, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("adjustTime.changed")
                }
                chips
                fine
                buttons
            }
            .padding(20)
        }
        .qrPaperBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adjustTime")
        .qrHaptic(.selection, trigger: model.scrubberPosition / 10)
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .interactiveDismissDisabled(busy)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                titleText
                Spacer(minLength: 12)
                subtitleText
            }
            VStack(alignment: .leading, spacing: 4) {
                titleText
                subtitleText
            }
        }
    }

    private var titleText: some View {
        Text(title).font(.qr(.title)).foregroundStyle(.qr.ink).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var subtitleText: some View {
        if let subtitle {
            Text(subtitle).font(.qr(.subheadline)).foregroundStyle(.qr.muted)
        }
    }

    private var chips: some View {
        FlowRow(spacing: 8) {
            ForEach(model.steps, id: \.self) { seconds in
                Button(AdjustTimeModel.stepText(seconds)) { model.step(seconds) }
                    .buttonStyle(.qr(.secondary, size: .medium))
                    .font(.qr(.mono))
                    .disabled(off || !model.canStep(seconds))
                    .accessibilityLabel(AdjustTimeModel.stepLabel(seconds))
                    .accessibilityIdentifier("adjustTime.step.\(AdjustTimeModel.stepId(seconds))")
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var fine: some View {
        let minus = Button("−1 s") { model.stepBack() }
            .buttonStyle(.qr(.secondary, size: .medium))
            .disabled(off || !model.canStepBack)
            .accessibilityLabel("1 second earlier")
            .accessibilityIdentifier("adjustTime.minus")
        let plus = Button("+1 s") { model.stepForward() }
            .buttonStyle(.qr(.secondary, size: .medium))
            .disabled(off || !model.canStepForward)
            .accessibilityLabel("1 second later")
            .accessibilityIdentifier("adjustTime.plus")
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                scrubber
                HStack(spacing: 10) {
                    minus
                    plus
                }
            }
        } else {
            HStack(spacing: 12) {
                minus
                scrubber
                plus
            }
        }
    }

    private var scrubber: some View {
        let bounds = model.scrubberBounds
        let span = bounds.lowerBound < bounds.upperBound ? bounds : bounds.lowerBound...(bounds.lowerBound + 1)
        let position = Binding<Double>(
            get: { Double(model.scrubberPosition) },
            set: { model.scrub(to: Int($0.rounded())) })
        return Slider(value: position, in: Double(span.lowerBound)...Double(span.upperBound), step: 1)
            .tint(Color.qr.accent)
            .disabled(off || bounds.lowerBound == bounds.upperBound)
            .accessibilityLabel("Time")
            .accessibilityValue(model.spokenReadout())
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.stepForward()
                case .decrement: model.stepBack()
                @unknown default: break
                }
            }
            .accessibilityIdentifier("adjustTime.scrubber")
    }

    private var buttons: some View {
        let stack =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        return stack {
            Button(action: onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.qr(.secondary, size: .large))
            .accessibilityIdentifier("adjustTime.cancel")
            Button {
                confirm()
            } label: {
                Group {
                    if busy { ProgressView() } else { Text(model.confirmTitle(verb: verb)) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.qr(.primary, size: .large))
            .disabled(off || !model.canConfirm)
            .accessibilityIdentifier("adjustTime.confirm")
        }
    }

    private func confirm() {
        let value = model.value
        busy = true
        Task {
            let outcome = await onConfirm(value)
            busy = false
            if case .changed(let range) = outcome { model.changed(range: range) }
        }
    }
}
#endif

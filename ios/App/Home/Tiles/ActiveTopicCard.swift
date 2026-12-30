import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// A timed topic with an open run, in home's "Active now" (active-surfaces.md §3.2), laid out top
/// down: the header (the glyph and name; the "…" of the topic's pages); the time (the open
/// segment's clock as big as fits, and beside it a smaller stack of the segment's label, the next
/// alert and the run's total); then one row of the primary (Lap or Next), Stop and Pause/Resume
/// whose widths say the state: running 3 : 1 : 1, paused 1 : 2 : 2, springing between the two.
/// No status pill. Tapping anywhere else opens the run screen. The buttons are
/// `RunControlsLayout.tile` over `RunActions.actions(for:)`: placed by role, titled by kind (§1.3).
///
/// Accessibility identifiers: `tile.<slug>` on the card; inside it `tile.<slug>.segment`,
/// `tile.<slug>.lap` (the segment's label), `tile.<slug>.alert`, `tile.<slug>.total`,
/// `tile.<slug>.sums` (the time per lap type),
/// `tile.<slug>.run` (the primary), `tile.<slug>.stop`, `tile.<slug>.pause` /
/// `tile.<slug>.resume`, `tile.<slug>.resuming`, and `tile.<slug>.menu` with its items
/// `tile.<slug>.menu.<page>` (`TopicPage`).
struct ActiveTopicCard: View {
    let topic: ViewTopic
    let run: LocalRun
    /// Taps outside the controls: the run screen.
    let onOpen: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The topic's colours (appearance.md §4.1), set by `.topicTheme(for:)`; the accent by default.
    @Environment(\.topicTheme) private var theme
    @QuickrReduceMotion private var reduceMotion
    /// The "…" circle: 44 pt at the default size, growing with the text beside it (`menuSide`).
    @ScaledMetric(relativeTo: .body) private var menuSize = QuickrMetrics.tapTarget
    /// `menuSize` from 44 pt up to a large button's height at the largest sizes (56 pt).
    private var menuSide: CGFloat { min(max(menuSize, QuickrMetrics.tapTarget), QuickrButtonSize.large.height) }

    var body: some View {
        let now = environment.runTicker.serverNow
        let paused = run.status == .paused
        let timer = run.timer
        // M1's actions with rows 11 and 14 (`RunActions.actions(for:)`, as the run screen has
        // them): none while a queued reopen awaits its ack (§3.3), all off during the cooldown.
        let controls = RunControlsLayout.tile(
            actions: environment.runActions.actions(for: run, timer: timer, now: RunInstant.date(now)))
        let alert = RunPresentation.alertLine(run.state, timer: timer, now: RunInstant.date(now))
        let slug = topic.topic.slug
        // The "…" over the header's trailing corner, after the rest in the tree, so VoiceOver reads
        // the summary, the buttons, then the "…" (§7).
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 12) {
                summary(now: now, paused: paused, alert: alert, slug: slug)
                if controls.primary != nil || controls.stop != nil || controls.pauseResume != nil {
                    buttonRow(controls, paused: paused, slug: slug)
                } else if run.resuming {
                    Text(RunHeaderText.state(resuming: true, paused: paused))
                        .font(.qr(.sansSemiBold, size: 16, relativeTo: .body))
                        .foregroundStyle(.qr.muted)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("tile.\(slug).resuming")
                }
            }
            pagesMenu(slug: slug)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Button(action: onOpen) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
        }
        .background(theme.tintSoft)
        .overlay(alignment: .leading) { theme.tint.frame(width: 4).accessibilityHidden(true) }
        .fixedSize(horizontal: false, vertical: true)
        .qrCard(border: theme.tint.opacity(0.45))
        .runTicking(!paused)
        .runLatencyFrame(run)  // run-epic.md §3.1: `tap.frame`
        .accessibilityElement(children: .contain)
        .accessibilityLabel(topic.topic.name)
        .accessibilityIdentifier("tile.\(slug)")
    }

    // MARK: - Header and time

    /// The header and the time: for VoiceOver one element (the name, the clock, the label and the
    /// total) that opens the run, read first (§7). The "…" sits over the header's trailing corner,
    /// its own element, last.
    private func summary(now: Int, paused: Bool, alert: String?, slug: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // The emoji when the topic has one; no initial, so an unthemed topic looks as before.
                TopicGlyphView(theme: theme, size: 24, fallbackInitial: false)
                Text(topic.topic.name)
                    .font(.qr(.title))
                    .tracking(-0.4)
                    .foregroundStyle(.qr.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: menuSide, alignment: .leading)
            // Room for the "…" over the corner.
            .padding(.trailing, menuSide + 8)
            timeBlock(now: now, paused: paused, alert: alert, slug: slug)
            sumsLine(now: now, slug: slug)
        }
        // Text passes taps through to the open button behind it.
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(paused ? [.isButton] : [.isButton, .updatesFrequently])
        .accessibilityHint("Opens the run")
        .accessibilityAction(.default, onOpen)
    }

    /// The open segment's clock on the left, as big as the block's height allows; on the right a
    /// smaller stack of what is being timed, the next alert and the run's total. Under the clock
    /// at accessibility sizes, or when the two don't fit side by side (an hour-long run).
    @ViewBuilder
    private func timeBlock(now: Int, paused: Bool, alert: String?, slug: String) -> some View {
        let segment = RunPresentation.segmentMs(run.state, now: now)
        let total = RunPresentation.activeMs(run.state, now: now)
        let open = run.state.open != nil
        let clock = RunDuration(
            ms: open ? segment : total, font: RunClockFont.card, ticking: !paused
        )
        .runClockSize()
        .foregroundStyle(paused ? Color.qr.muted : .qr.ink)
        .accessibilityIdentifier("tile.\(slug).segment")
        let shown = open ? total : nil
        let stacked = VStack(alignment: .leading, spacing: 6) {
            clock
            details(.leading, total: shown, alert: alert, slug: slug)
        }
        if typeSize.isAccessibilitySize {
            stacked
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 12) {
                    clock.fixedSize()
                    Spacer(minLength: 0)
                    details(.trailing, total: shown, alert: alert, slug: slug)
                }
                stacked
            }
        }
    }

    /// The stack beside the clock, aligned to `edge`: two rows of a caption and its value, "now"
    /// with the open segment's label ("Lap 7", "Rest · lap 4", "Shower") and "total" with the
    /// run's total, their captions in one column and their values in the other; then the alert
    /// line. With nothing open the clock is the total, so the stack is empty.
    private func details(_ edge: HorizontalAlignment, total: Int?, alert: String?, slug: String) -> some View {
        let lap = RunHeadline.text(run)
        let paused = run.status == .paused
        return VStack(alignment: edge, spacing: 3) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
                if let lap {
                    GridRow {
                        caption("now")
                        Text(lap)
                            .font(.qr(.sansSemiBold, size: 17, relativeTo: .headline))
                            .foregroundStyle(.qr.ink)
                            .multilineTextAlignment(edge == .trailing ? .trailing : .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .gridColumnAlignment(edge)
                            // Read as "Paused, Lap 7" while paused: the screen shows it as Resume.
                            .accessibilityLabel(paused ? "Paused, \(lap)" : lap)
                            .accessibilityIdentifier("tile.\(slug).lap")
                    }
                }
                if let total {
                    GridRow {
                        caption("total")
                        Text(DurationFormat.format(total))
                            .font(.qr(.sansSemiBold, size: 20, relativeTo: .title3))
                            .monospacedDigit()
                            .foregroundStyle(.qr.inkSoft)
                            .lineLimit(1)
                            .fixedSize()
                            .gridColumnAlignment(edge)
                            .accessibilityLabel("total \(RunPresentation.spoken(total))")
                            .accessibilityIdentifier("tile.\(slug).total")
                    }
                }
            }
            if let alert {
                Label(alert, systemImage: "bell")
                    .font(.qr(.footnote))
                    .foregroundStyle(.qr.inkSoft)
                    .multilineTextAlignment(edge == .trailing ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tile.\(slug).alert")
            }
        }
    }

    /// A row's caption in the details' first column ("NOW", "TOTAL"); the value beside it is read.
    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.qr(.sansSemiBold, size: 11, relativeTo: .caption2))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(.qr.muted)
            .fixedSize()
            .gridColumnAlignment(.leading)
            .accessibilityHidden(true)
    }

    /// The run's time per lap type so far, the open lap included, each with this iPhone's target
    /// when it has one: "Inhale 1:12 / 2:00 · Hold 0:40 · Rest 3:10", the open lap's type
    /// emphasised. Nothing for a run without lap types.
    @ViewBuilder
    private func sumsLine(now: Int, slug: String) -> some View {
        let sums = RunPresentation.lapSums(run.state, timer: run.timer, now: now)
        if !sums.isEmpty {
            sums.enumerated().reduce(Text("")) { line, item in
                let (index, sum) = item
                var part = "\(sum.label) \(DurationFormat.format(sum.ms))"
                if let target = environment.lapTargets.ms(topicId: run.topicId, lapType: sum.key) {
                    part += " / \(DurationFormat.format(target))"
                }
                let text =
                    sum.isCurrent
                    ? Text(part).fontWeight(.semibold).foregroundStyle(Color.qr.ink)
                    : Text(part)
                // Interpolated, not `+`: the parts keep their own weight and colour.
                return Text("\(line)\(index > 0 ? " · " : "")\(text)")
            }
            .font(.qr(.footnote))
            .monospacedDigit()
            .foregroundStyle(.qr.inkSoft)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(
                sums.map { sum in
                    let target = environment.lapTargets.ms(topicId: run.topicId, lapType: sum.key)
                    return "\(sum.label) \(RunPresentation.spoken(sum.ms))"
                        + (target.map { " of \(RunPresentation.spoken($0))" } ?? "")
                }.joined(separator: ", ")
            )
            .accessibilityIdentifier("tile.\(slug).sums")
        }
    }

    /// The topic's pages (`TopicPage`): the card stands in for the topic's tile, whose tap opens
    /// them, so the card must still reach them. An outlined circle of at least 44 pt, last in the order.
    private func pagesMenu(slug: String) -> some View {
        Menu {
            TopicPageItems(ref: TopicLinkRef(topic: topic.topic), prefix: "tile.\(slug).menu")
        } label: {
            Image(systemName: "ellipsis")
                .font(.qr(.sansSemiBold, size: 16, relativeTo: .body))
                .foregroundStyle(.qr.inkSoft)
                .frame(width: menuSide, height: menuSide)
                .background(Color.qr.surface, in: Circle())
                .overlay { Circle().strokeBorder(Color.qr.lineStrong, lineWidth: 1) }
                .contentShape(Circle())
        }
        .accessibilityLabel("\(topic.topic.name): topic pages")
        .accessibilityHint("Stats, entries, questions and settings")
        .accessibilityIdentifier("tile.\(slug).menu")
    }

    // MARK: - Buttons

    /// The primary, Stop and Pause/Resume in one row, in that order, their widths by state
    /// (running 3 : 1 : 1, paused 1 : 2 : 2) and springing between them with a slight overshoot
    /// (`QuickrMotion.jiggle`; at once under Reduce Motion). Stacked full width at accessibility
    /// sizes.
    private func buttonRow(_ controls: RunControlsLayout.Tile, paused: Bool, slug: String) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(WeightedRow(spacing: 8))
        return layout {
            if let primary = controls.primary {
                control(primary, id: "run", variant: .primary, stacked: stacked)
                    .layoutValue(key: RowWeight.self, value: paused ? 1 : 3)
            }
            if let stop = controls.stop {
                // The brand accent; outlined on an untinted topic, whose primary is the accent already.
                control(stop, id: "stop", variant: theme.isTinted ? .accent : .accentOutline, stacked: stacked)
                    .layoutValue(key: RowWeight.self, value: paused ? 2 : 1)
            }
            if let pauseResume = controls.pauseResume {
                control(pauseResume, id: pauseResume.id, variant: .secondary, stacked: stacked)
                    .layoutValue(key: RowWeight.self, value: paused ? 2 : 1)
            }
        }
        .animation(QuickrMotion.animation(QuickrMotion.jiggle, reduceMotion: reduceMotion), value: paused)
    }

    /// One 56 pt button: its icon and title, or the icon alone in a slot too narrow for both
    /// (its spoken name is always the full one).
    private func control(
        _ action: RunAction, id: String, variant: QuickrButtonVariant, stacked: Bool
    ) -> some View {
        Button {
            perform(action)
        } label: {
            Group {
                if stacked {
                    // Full width: the whole title, wrapping rather than clipped.
                    Label(action.title, systemImage: action.systemImage)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Label(action.title, systemImage: action.systemImage)
                            .lineLimit(1)
                            .fixedSize()
                        Label(action.title, systemImage: action.systemImage)
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.qr(variant, size: .large, horizontalPadding: stacked ? nil : 8))
        .disabled(!action.enabled)
        .accessibilityLabel(action.spokenTitle(topic: topic.topic.name))
        .accessibilityIdentifier("tile.\(topic.topic.slug).\(id)")
    }

    // MARK: - Taps

    /// One of the card's controls. The card only ever holds an open run's primary (Next or Lap),
    /// Stop and Pause/Resume; anything else has no tap here.
    private func perform(_ action: RunAction) {
        RunActions.touched(action, surface: "home.card")  // run-epic.md §3.1
        // Captured now: a second tap before the card catches up targets what it showed.
        let (run, expect, environment) = (run, RunTapExpect(run), environment)
        let type: RunTapType
        switch action.kind {
        case .next: type = .next
        case .lap: type = .lap
        case .pause: type = .pause
        case .resume: type = .resume
        case .stop:
            let (name, link) = (topic.topic.name, TopicLinkRef(id: topic.topic.id))
            Task {
                if let outcome = await environment.runActions.stop(run: run, topicName: name, expect: expect) {
                    showStopOutcome(outcome, run: run, ref: link, in: environment)
                }
            }
            return
        case .start, .skip, .addDetails, .reopen, .revert, .discard:
            return
        }
        Task { await environment.runActions.tap(type, run: run, expect: expect) }
    }
}

/// The card's button row: each subview as wide as its share (`RowWeight`) of the row's width after
/// the gaps, all as tall as the tallest. A change of weights animates the frames.
private struct WeightedRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        let width = proposal.width ?? (subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +) + gaps)
        let height =
            zip(subviews, widths(width, subviews))
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }

    private func widths(_ width: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        let weights = subviews.map { $0[RowWeight.self] }
        let total = weights.reduce(0, +)
        let room = max(width - spacing * CGFloat(max(subviews.count - 1, 0)), 0)
        return weights.map { total > 0 ? room * $0 / total : 0 }
    }
}

/// A button's share of `WeightedRow`.
private struct RowWeight: LayoutValueKey {
    static let defaultValue: CGFloat = 1
}

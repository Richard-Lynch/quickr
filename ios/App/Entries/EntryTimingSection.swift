import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// A timed entry's times, read-only (timers.md §11.2 "Entry details"): the total, then each
/// segment with its active time and, in the same list, the pauses between the segments they fall
/// in (content-display.md §3.2, `EntryTimingModel.rows`), then the skipped steps. Nothing for an
/// untimed entry.
///
/// Accessibility identifiers: `entry.timing`, `entry.timing.total`, and 0-based in order
/// `entry.timing.segment.<i>`, `entry.timing.skipped.<i>` and `entry.timing.pause.<i>`.
/// `onEdit`, when given, adds an "Edit all times…" button (`entry.timing.edit`); `editUnavailable`
/// says why there's none. Both sit under the header, beside Resume run (`entry.resume`, with
/// `showsResume`), so they are reachable without scrolling past the rows (lap-move.md §4.3).
/// `showsStatus` adds the "edited" and "incomplete" badges (the edit screen). With `onEditEnd`, a
/// segment row is a button that opens Edit times at that segment's end (its time shows in the
/// accent, with a pencil), so a lap point is moved where the user looks for it.
///
/// A typed lap shows its type in a neutral badge. With `actions` (the entry detail), lap and pause
/// rows get a one-tap Remove beside them (`entry.timing.remove.<i>`,
/// `entry.timing.pause.remove.<j>`; `EntryTimingModel.remove`) behind a confirmation, and a
/// queued remove's re-projected timing shows "Waiting" (`entry.timing.pending`) until the ack.
///
/// With `actions`, rows also get Move… beside Remove (lap-move.md §4.3: `entry.timing.move.<i>`,
/// `entry.timing.pause.move.<j>`; `EntryActionsModel.moveAction`), and both sit in the row's
/// context menu. Move opens the adjust-time sheet over the boundary's window; a pause row first
/// asks "Move start" / "Move end" (each only when that edge can move). Without the run's events
/// Move is disabled ("Connect to move times.").
///
/// At accessibility sizes a row stacks (#280): the label, its badge and its time each get the
/// whole width, one under the other, and the Remove sits under them, where side by side they cut
/// "Rest 1" to a couple of letters per line.
struct EntryTimingSection: View {
    let timing: Timing?
    /// The steps' labels by key, for the skipped ones (a step skipped has no segment to name it);
    /// a key not here reads as itself.
    var stepLabels: [String: String] = [:]
    /// The run's version's lap types, for the typed laps' badges.
    var lapTypes: [TopicTimer.LapType] = []
    var onEdit: (() -> Void)?
    /// Opens Edit times at segment `i`'s end (a tap on its row).
    var onEditEnd: ((Int) -> Void)?
    var showsStatus = false
    var editUnavailable: String?
    var actions: EntryActionsModel?
    /// Resume run beside Edit all times… (the edit screen; it needs `actions`).
    var showsResume = false
    @State private var confirming: EntryTimingModel.Remove?
    /// A pause row's "Move start" / "Move end" choice.
    @State private var choosing: EntryTimingModel.Move?
    /// The open adjust-time sheet over one boundary or edge.
    @State private var moving: EntryMoveRequest?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let timing {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Timing").font(.qr(.label)).foregroundStyle(.qr.inkSoft).accessibilityAddTraits(.isHeader)
                    if showsStatus && timing.edited { QuickrBadge("edited", tone: .info) }
                    if showsStatus && !timing.complete { QuickrBadge("incomplete", tone: .warn) }
                    if actions?.isPending == true {
                        QuickrBadge("Waiting", icon: .clock, tone: .info)
                            .accessibilityLabel("Change waiting to sync")
                            .accessibilityIdentifier("entry.timing.pending")
                    }
                    Spacer()
                    RunDuration(ms: timing.activeMs, font: .qr(.callout))
                        .accessibilityLabel("Total \(RunPresentation.spoken(timing.activeMs))")
                        .accessibilityIdentifier("entry.timing.total")
                }
                timingActions
                VStack(spacing: 0) {
                    let rows = EntryTimingModel.rows(timing)
                    ForEach(Array(rows.enumerated()), id: \.element.id) { position, row in
                        if position > 0 { Divider() }
                        switch row {
                        case .segment(let index, let segment):
                            let badge = EntryTimingModel.lapTypeBadge(segment, lapTypes: lapTypes)
                            rowLayout {
                                segmentRow(index) {
                                    segmentLayout {
                                        Text(segment.label).font(.qr(.body)).foregroundStyle(.qr.ink)
                                        if let badge { QuickrBadge(badge) }
                                        if !stacked { Spacer() }
                                        HStack(spacing: 4) {
                                            RunDuration(ms: segment.activeMs)
                                            if onEditEnd != nil { Image(systemName: "pencil").font(.qr(.caption)) }
                                        }
                                        .foregroundStyle(onEditEnd != nil ? Color.qr.accentStrong : Color.qr.muted)
                                    }
                                    .frame(
                                        maxWidth: .infinity, minHeight: QuickrMetrics.tapTarget, alignment: .leading
                                    )
                                    .padding(.vertical, stacked ? 8 : 0)
                                    .contentShape(Rectangle())
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(
                                    [
                                        segment.label, badge.map { "type \($0)" },
                                        RunPresentation.spoken(segment.activeMs),
                                    ]
                                    .compactMap { $0 }.joined(separator: ", ")
                                )
                                .accessibilityAddTraits(onEditEnd != nil ? .isButton : [])
                                .accessibilityHint(onEditEnd != nil ? "Opens Edit times at its end." : "")
                                .accessibilityAction { onEditEnd?(index) }
                                .accessibilityIdentifier("entry.timing.segment.\(index)")
                                .contextMenu { rowMenu(row) }
                                moveButton(row)
                                removeButton(row)
                            }
                            .padding(.horizontal, 14)
                        case .pause(let index, let pause):
                            let ms = pause.end - pause.start
                            rowLayout {
                                HStack {
                                    Text("Paused · \(DurationFormat.format(ms))")
                                        .font(.qr(.footnote))
                                        .foregroundStyle(.qr.muted)
                                    Spacer()
                                }
                                .frame(minHeight: QuickrMetrics.tapTarget)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Paused, \(RunPresentation.spoken(ms))")
                                .accessibilityIdentifier("entry.timing.pause.\(index)")
                                .contextMenu { rowMenu(row) }
                                moveButton(row)
                                removeButton(row)
                            }
                            .padding(.horizontal, 14)
                        }
                    }
                }
                .qrCard()
                ForEach(Array(timing.skipped.enumerated()), id: \.offset) { index, step in
                    Text("Skipped: \(stepLabels[step] ?? step)")
                        .font(.qr(.footnote))
                        .foregroundStyle(.qr.muted)
                        .accessibilityIdentifier("entry.timing.skipped.\(index)")
                }
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("entry.timing")
            .alert(
                confirming?.title ?? "",
                isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                presenting: confirming
            ) { remove in
                Button("Remove", role: .destructive) {
                    guard let actions else { return }
                    Task { await actions.remove(remove) }
                }
                .accessibilityIdentifier("entry.timing.remove.confirm")
                Button("Cancel", role: .cancel) {}
            } message: { remove in
                Text(remove.message)
            }
            .confirmationDialog(
                "Move the pause",
                isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
                titleVisibility: .visible, presenting: choosing
            ) { move in
                ForEach(move.choices) { choice in
                    Button(choice.title) { open(choice, in: timing) }
                        .accessibilityIdentifier("entry.timing.pause.move.\(choice.target.edge.isStart ? "start" : "end")")
                }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(item: $moving) { request in
                AdjustTimeSheet(
                    title: request.title, subtitle: nil, anchor: request.target.at,
                    range: request.target.range(now: RunInstant.milliseconds(Date())), mode: .move, verb: "Move",
                    preview: request.preview, onConfirm: { await confirmMove(request, to: $0) },
                    onCancel: { moving = nil })
            }
        }
    }

    // MARK: - Move (lap-move.md §4.3)

    /// The row's Move…, when it has one (the detail only): beside Remove.
    @ViewBuilder private func moveButton(_ row: EntryTimingModel.Row) -> some View {
        if let actions, let move = actions.moveAction(row) {
            QuickrIconButton(.clock, label: move.label, small: true) { startMove(move) }
                .disabled(!move.enabled)
                .opacity(move.enabled ? 1 : 0.4)
                .accessibilityHint(move.hint ?? "Pick a new time for this boundary.")
                .accessibilityIdentifier(move.identifier)
        }
    }

    /// The row's context menu: Move… and Remove…, each when enabled.
    @ViewBuilder private func rowMenu(_ row: EntryTimingModel.Row) -> some View {
        if let actions {
            if let move = actions.moveAction(row) {
                Button("Move…", systemImage: "clock") { startMove(move) }
                    .disabled(!move.enabled)
            }
            if let remove = actions.removeAction(row) {
                Button("Remove…", systemImage: "trash", role: .destructive) { confirming = remove }
                    .disabled(!remove.enabled)
            }
        }
    }

    /// A segment's Move opens the sheet; a pause's asks which edge first.
    private func startMove(_ move: EntryTimingModel.Move) {
        guard move.enabled, let timing else { return }
        if move.identifier.hasPrefix("entry.timing.pause.") {
            choosing = move
        } else if let choice = move.choices.first {
            open(choice, in: timing, title: move.sheetTitle)
        }
    }

    private func open(_ choice: EntryTimingModel.Move.Choice, in timing: Timing, title: String? = nil) {
        let target = choice.target
        switch target.edge {
        case .segmentStart(let index):
            moving = EntryMoveRequest(target: target, title: title ?? choice.title) { to in
                RunMovePreview.boundary(
                    index: index, at: target.at, to: to, segments: timing.segments, open: nil, pauses: timing.pauses,
                    now: timing.endedAt)
            }
        case .pauseStart(let j), .pauseEnd(let j):
            let pause =
                timing.pauses.first { p in
                    p.startId?.lowercased() == target.target || p.endId?.lowercased() == target.target
                } ?? (j < timing.pauses.count ? timing.pauses[j] : nil)
            moving = EntryMoveRequest(
                target: target, title: target.edge.isStart ? "Move the pause’s start" : "Move the pause’s end"
            ) { to in pause.map { RunMovePreview.pause($0, edge: target.edge, to: to) } ?? "" }
        case .runStart, .runEnd, .mark:
            break  // run-epic.md §2.3: the timeline's handles (stream 4); no row offers them yet
        }
    }

    /// The sheet's confirm: enqueued → closed (the entry re-projects, "Waiting"); refused out of
    /// range → pick again in the window as it is now.
    private func confirmMove(_ request: EntryMoveRequest, to: Int) async -> AdjustTimeOutcome {
        guard let actions else { return .failed }
        switch await actions.move(request.target, to: to) {
        case .enqueued:
            moving = nil
            return .done
        case .refused(let refused):
            return .changed(range: refused.reason == .outOfRange ? refused.range : nil)
        case .failed:
            return .failed
        }
    }

    /// Accessibility sizes stack a row (#280).
    private var stacked: Bool { typeSize.isAccessibilitySize }

    /// A row's text, then its Remove: side by side, or the Remove under the text.
    private var rowLayout: AnyLayout {
        stacked ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
    }

    /// A lap's label, badge and time: one line, or one under the other.
    private var segmentLayout: AnyLayout {
        stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
    }

    /// A segment row's label and time: a button to its end in Edit times with `onEditEnd`.
    @ViewBuilder private func segmentRow(_ index: Int, @ViewBuilder _ content: () -> some View) -> some View {
        if let onEditEnd {
            Button {
                onEditEnd(index)
            } label: {
                content()
            }
            .buttonStyle(.plain)
        } else {
            content()
        }
    }

    /// The row's Remove, when it has one (the detail only): its own accessibility element, beside
    /// the row's.
    @ViewBuilder private func removeButton(_ row: EntryTimingModel.Row) -> some View {
        if let actions, let remove = actions.removeAction(row) {
            QuickrIconButton(.trash, label: remove.label, small: true) { confirming = remove }
                .disabled(!remove.enabled)
                .opacity(remove.enabled ? 1 : 0.4)
                .accessibilityHint(remove.hint ?? "")
                .accessibilityIdentifier(remove.identifier)
        }
    }
}

extension EntryTimingSection {
    /// Resume run and Edit all times… side by side (stacked when they don't fit), or why Edit
    /// times isn't offered (lap-move.md §4.3).
    @ViewBuilder fileprivate var timingActions: some View {
        let resume = showsResume ? actions.map { ResumeRunButton(actions: $0) } : nil
        let edit = onEdit.map { onEdit in
            Button("Edit all times…", action: onEdit)
                .buttonStyle(.qr(.secondary, size: .small))
                .accessibilityHint("Edit every boundary. Resume and late taps stop working once you save.")
                .accessibilityIdentifier("entry.timing.edit")
        }
        if resume != nil || edit != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    resume
                    edit
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    resume
                    edit
                }
            }
        }
        if onEdit == nil, let editUnavailable {
            Text(editUnavailable).font(.qr(.footnote)).foregroundStyle(.qr.muted)
                .accessibilityIdentifier("entry.timing.editUnavailable")
        }
    }
}

/// Resume run (`entry.resume`, content-display.md §3.2): a reopen of the entry's run from its
/// timing, offered while `EntryActionsModel.offersResume` holds (checked each minute, for the
/// 7-day window). Once it is queued the store projects the run "resuming" and the screen goes to
/// it (OQ-14).
struct ResumeRunButton: View {
    let actions: EntryActionsModel
    @State private var sending = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            if actions.offersResume(now: context.date) {
                Button {
                    guard !sending else { return }
                    sending = true
                    Task {
                        await actions.resume(now: Date())
                        sending = false
                    }
                } label: {
                    Label("Resume run", systemImage: "play")
                }
                .buttonStyle(.qr(.secondary, size: .small))
                .disabled(sending)
                .accessibilityHint("Reopens this run where it stopped.")
                .accessibilityIdentifier("entry.resume")
            }
        }
    }
}

/// An open move sheet on the entry detail: the boundary or edge, the title, the preview line.
struct EntryMoveRequest: Identifiable {
    let id = UUID()
    let target: RunMoveTarget
    let title: String
    let preview: (Int) -> String
}

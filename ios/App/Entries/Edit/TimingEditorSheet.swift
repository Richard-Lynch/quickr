import QuickrCore
import QuickrUI
import SwiftUI

/// The Edit times sheet (the PWA's `TimingEditor`): the start, each segment's step (or lap) and
/// end, the steps without a segment (skipped or not reached), and the pauses. Every time has
/// steppers under it (−1 min … +1 min) that move it without typing, clamped so it never crosses
/// its neighbours (`TimingDraft.nudge`). Durations update as you type or step; Save sends the
/// whole edit, checked first with the server's rules. Opened from a lap row (`editor.focus`), it
/// scrolls to that time, marks it and puts VoiceOver on its steppers.
struct TimingEditorSheet: View {
    /// What saving costs (lap-move.md §4.3): `edited` hides Resume and voids later taps.
    static let warning = "Resume and late taps stop working once you save."

    @Bindable var editor: TimingEditModel
    let save: () -> Void
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var voiceOverAt: TimingDraft.Boundary?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    if editor.isStale {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(TimingEditModel.staleTitle).font(.qr(.label))
                                Text(TimingEditModel.staleText).font(.qr(.subheadline))
                                Button {
                                    Task { await editor.reload() }
                                } label: {
                                    HStack {
                                        if editor.isReloading { ProgressView() }
                                        Text("Reload times")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(editor.isReloading)
                                .accessibilityIdentifier("timing.reload")
                            }
                            .listRowBackground(Color.qr.warnSoft)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("timing.stale")
                        }
                    } else if let message = editor.serverMessage {
                        Section {
                            Text(message).font(.qr(.label)).foregroundStyle(.qr.danger)
                                .accessibilityIdentifier("timing.banner")
                        }
                    }
                    if let error = editor.formError {
                        Section { Text(error).foregroundStyle(.qr.danger) }
                    }
                    Section {
                        timeField("Started", text: $editor.draft.startedAt, boundary: .start, id: "timing.startedAt")
                            .id(Self.rowId(.start))
                    } footer: {
                        // lap-move.md §4.3: the cost, before the first save (the PWA's sheet says it too).
                        let warning = Text(Self.warning).foregroundStyle(QuickrTone.warn.foreground)
                        Text("The run’s end is the entry’s time. \(warning)")
                            .accessibilityIdentifier("timing.warning")
                    }
                    segments
                    if !editor.unreached.isEmpty { skips }
                    pauses
                    Section {
                        let checked = editor.checked
                        HStack {
                            Text("Total")
                            Spacer()
                            Text(checked.activeMs.map(DurationFormat.format) ?? "—").font(.qr(.mono))
                                .accessibilityIdentifier("timing.total")
                            if let paused = checked.pausedMs, paused > 0 {
                                Text("· \(DurationFormat.format(paused)) paused").foregroundStyle(.qr.muted)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .task {
                    // After the sheet's presentation, or the list has no rows to scroll to yet.
                    guard let focus = editor.focus else { return }
                    try? await Task.sleep(for: .milliseconds(400))
                    withAnimation { proxy.scrollTo(Self.rowId(focus), anchor: .center) }
                    voiceOverAt = focus
                }
            }
            .disabled(editor.isSaving)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Edit all times")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).accessibilityIdentifier("timing.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) {
                        if editor.isSaving { ProgressView() } else { Text("Save times") }
                    }
                    .disabled(editor.isStale || editor.isSaving || editor.isReloading)
                    .accessibilityIdentifier("timing.save")
                }
            }
            .interactiveDismissDisabled(editor.isSaving)
        }
    }

    private var segments: some View {
        Section("Segments") {
            let checked = editor.checked
            ForEach(Array(editor.draft.segments.enumerated()), id: \.element.id) { i, segment in
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Segment \(i + 1)", selection: stepBinding(i)) {
                        ForEach(editor.steps, id: \.key) { Text($0.label).tag(String?.some($0.key)) }
                        if let step = segment.step, !editor.steps.contains(where: { $0.key == step }) {
                            Text(step).tag(String?.some(step))
                        }
                        Text(editor.lapChoice(i)).tag(String?.none)
                    }
                    .accessibilityIdentifier("timing.segment\(i).step")
                    errorText("segments.\(i).step")
                    timeField(
                        "Segment \(i + 1) ended", text: endBinding(i), boundary: .segmentEnd(i),
                        id: "timing.segment\(i).end",
                        hint: checked.segments.indices.contains(i) ? hint(checked.segments[i]) : nil)
                }
                .id(Self.rowId(.segmentEnd(i)))
                .swipeActions {
                    if editor.draft.segments.count > 1 {
                        Button("Remove", role: .destructive) { editor.draft.segments.remove(at: i) }
                    }
                }
            }
            Button {
                editor.draft.addSegment(steps: editor.steps)
            } label: {
                Label("Add segment", systemImage: "plus")
            }
            .accessibilityIdentifier("timing.addSegment")
        }
    }

    private var skips: some View {
        Section {
            ForEach(editor.unreached, id: \.key) { step in
                let at = editor.draft.skipped.firstIndex(of: step.key)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(
                        "Skipped \(step.label)",
                        isOn: Binding(
                            get: { editor.draft.skipped.contains(step.key) },
                            set: { editor.draft.setSkipped(step.key, $0, steps: editor.steps) }))
                    if let at { errorText("skipped.\(at)") }
                }
            }
        } header: {
            Text("Steps without a segment")
        } footer: {
            Text("Tick a step that was skipped; leave it clear if the run stopped before it.")
        }
    }

    private var pauses: some View {
        Section("Pauses") {
            if editor.draft.pauses.isEmpty {
                Text("No pauses.").foregroundStyle(.qr.muted)
            }
            ForEach(Array(editor.draft.pauses.enumerated()), id: \.element.id) { i, _ in
                VStack(alignment: .leading, spacing: 6) {
                    timeField(
                        "Pause \(i + 1) started", text: pauseBinding(i, \.start), boundary: .pauseStart(i),
                        id: "timing.pause\(i).start")
                    timeField(
                        "Pause \(i + 1) ended", text: pauseBinding(i, \.end), boundary: .pauseEnd(i),
                        id: "timing.pause\(i).end")
                }
                .id(Self.rowId(.pauseStart(i)))
                .swipeActions {
                    Button("Remove", role: .destructive) { editor.draft.pauses.remove(at: i) }
                }
            }
            Button {
                editor.draft.addPause()
            } label: {
                Label("Add pause", systemImage: "plus")
            }
            .accessibilityIdentifier("timing.addPause")
        }
    }

    /// The list row a time sits in (a pause's two times share one), for `scrollTo`.
    private static func rowId(_ boundary: TimingDraft.Boundary) -> String {
        switch boundary {
        case .start: "row.start"
        case .segmentEnd(let i): "row.segment\(i)"
        case .pauseStart(let i), .pauseEnd(let i): "row.pause\(i)"
        }
    }

    private func hint(_ shown: TimingDraft.ShownSegment) -> String? {
        guard let active = shown.activeMs else { return nil }
        let paused = (shown.pausedMs ?? 0) > 0 ? " (\(DurationFormat.format(shown.pausedMs ?? 0)) paused)" : ""
        return "\(shown.label): \(DurationFormat.format(active))\(paused)"
    }

    /// A time with seconds as text (`2026-10-24 07:15:30`), its steppers, its error, and a
    /// clock-change note or the segment's live duration. The field is adjustable too: VoiceOver's
    /// swipe up or down moves it a second. At accessibility sizes, where the whole text was cut
    /// to "2026-10-2…", the date gets a smaller line of its own (`<id>.date`) and the field
    /// (`<id>`) holds the time of day, which the steppers move.
    private func timeField(
        _ label: String, text: Binding<String>, boundary: TimingDraft.Boundary, id: String, hint: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.qr(.label))
            if typeSize.isAccessibilitySize {
                timeText("yyyy-mm-dd", text: datePart(text), font: .qr(.monoCaption))
                    .accessibilityLabel("\(label), date")
                    .accessibilityIdentifier("\(id).date")
                timeText("hh:mm:ss", text: timeOfDayPart(text))
                    .accessibilityLabel("\(label), time")
                    .accessibilityIdentifier(id)
                    .accessibilityAdjustableAction(adjusting(boundary))
            } else {
                timeText("yyyy-mm-dd hh:mm:ss", text: text)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier(id)
                    .accessibilityAdjustableAction(adjusting(boundary))
            }
            steppers(label, boundary: boundary, id: id)
            errorText(boundary.path)
            if let note = editor.draft.localTimeNote(text.wrappedValue) ?? hint {
                Text(note).font(.qr(.caption)).foregroundStyle(.qr.muted)
                    .accessibilityIdentifier("\(id).hint")
            }
        }
        // The time a lap row opened the sheet at: marked until the sheet closes.
        .padding(editor.focus == boundary ? 8 : 0)
        .background {
            if editor.focus == boundary {
                RoundedRectangle(cornerRadius: 12).fill(Color.qr.accentSoft)
            }
        }
    }

    /// A field of a time's text, or of its date or time of day.
    private func timeText(_ prompt: String, text: Binding<String>, font: Font = .qr(.mono)) -> some View {
        TextField(prompt, text: text)
            .font(font)
            .keyboardType(.numbersAndPunctuation)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    /// VoiceOver's swipe up or down moves the time a second.
    private func adjusting(_ boundary: TimingDraft.Boundary) -> (AccessibilityAdjustmentDirection) -> Void {
        { direction in
            switch direction {
            case .increment: editor.nudge(boundary, by: 1)
            case .decrement: editor.nudge(boundary, by: -1)
            @unknown default: break
            }
        }
    }

    /// −1 min, −10 s, −1 s, +1 s, +10 s, +1 min under a time (`timing.segment1.end.step.-10`): each
    /// a button named in full ("Segment 2 ended: 10 seconds earlier"); a step clamps at the
    /// neighbours, and one that can't move the time at all is disabled. Two rows of three at
    /// accessibility sizes.
    private func steppers(_ label: String, boundary: TimingDraft.Boundary, id: String) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 6), count: typeSize.isAccessibilitySize ? 3 : 6)
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(TimingDraft.nudgeSteps, id: \.self) { seconds in
                let enabled = editor.canNudge(boundary, by: seconds)
                Button {
                    editor.nudge(boundary, by: seconds)
                } label: {
                    // A capsule of its own: the bordered style's padding cut "−1 min" to "−1 m…".
                    Text(AdjustTimeModel.stepText(seconds))
                        .font(.qr(.monoCaption))
                        .foregroundStyle(.qr.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: QuickrMetrics.tapTarget)
                        .background(Color.qr.sunken, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.qr.line))
                        .contentShape(Capsule())
                }
                .buttonStyle(QuickrPressStyle())
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
                .accessibilityLabel("\(label): \(AdjustTimeModel.stepLabel(seconds))")
                .accessibilityIdentifier("\(id).step.\(AdjustTimeModel.stepId(seconds))")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Move \(label)")
        .accessibilityFocused($voiceOverAt, equals: boundary)
    }

    @ViewBuilder private func errorText(_ path: String) -> some View {
        if let error = editor.error(path) {
            Text(error).font(.qr(.footnote)).foregroundStyle(.qr.danger)
                .accessibilityLabel("Error: \(error)")
        }
    }

    // Bindings read the draft now, by index, never a captured value (see `BuilderBindings`).
    private func stepBinding(_ i: Int) -> Binding<String?> {
        Binding(
            get: { editor.draft.segments.indices.contains(i) ? editor.draft.segments[i].step : nil },
            set: { editor.draft.setSegmentStep(i, $0) })
    }

    private func endBinding(_ i: Int) -> Binding<String> {
        Binding(
            get: { editor.draft.segments.indices.contains(i) ? editor.draft.segments[i].endedAt : "" },
            set: { if editor.draft.segments.indices.contains(i) { editor.draft.segments[i].endedAt = $0 } })
    }

    /// A time's date (`TimingEditClock.split`), written back with its time of day.
    private func datePart(_ text: Binding<String>) -> Binding<String> {
        Binding(
            get: { TimingEditClock.split(text.wrappedValue).date },
            set: {
                text.wrappedValue = TimingEditClock.joined(
                    date: $0, time: TimingEditClock.split(text.wrappedValue).time)
            })
    }

    /// A time's time of day, written back with its date.
    private func timeOfDayPart(_ text: Binding<String>) -> Binding<String> {
        Binding(
            get: { TimingEditClock.split(text.wrappedValue).time },
            set: {
                text.wrappedValue = TimingEditClock.joined(
                    date: TimingEditClock.split(text.wrappedValue).date, time: $0)
            })
    }

    private func pauseBinding(_ i: Int, _ path: WritableKeyPath<TimingDraft.Pause, String>) -> Binding<String> {
        Binding(
            get: { editor.draft.pauses.indices.contains(i) ? editor.draft.pauses[i][keyPath: path] : "" },
            set: { if editor.draft.pauses.indices.contains(i) { editor.draft.pauses[i][keyPath: path] = $0 } })
    }
}

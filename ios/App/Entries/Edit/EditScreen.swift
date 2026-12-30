import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// `/t/:ref/entries/:id` (the PWA's `EntryEditPage`): finds the topic, the entry as the store shows
/// it and the questions of the version it was logged with, then shows `EditView`. The store and its
/// binding are taken together, so the save and the delete act in the store the entry came from.
struct EditScreen: View {
    let ref: TopicLinkRef
    let entryId: UUID
    /// `?times=1`: open "Edit all times…" as soon as it is offered.
    var editTimes = false
    @Environment(AppEnvironment.self) private var environment
    @State private var load = Load.loading

    private enum Load {
        case loading
        case ready(EditModel, EntriesModel.Row, LocalStore, EntryActionsModel)
        /// A create the server refused: it is fixed on the record screen.
        case refused
        case gone
        case missingTopic
        case failed(String)
    }

    var body: some View {
        content
            .task(id: environment.session?.binding) { if case .loading = load { await start() } }
    }

    @ViewBuilder private var content: some View {
        switch load {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .qrPaperBackground()
                .navigationTitle("Edit entry")
        case .ready(let model, let row, let store, let actions):
            EditView(model: model, row: row, actions: actions, opensTimes: editTimes)
                // The topic's local runs: Resume run's A15 rule, and OQ-14 (content-display.md
                // §3.2): an entry whose run is open or finishing here isn't shown as an entry, so
                // the route goes to the run (a Resume tapped here lands there too, "Resuming…").
                .task { await actions.observe() }
                // lap-move.md §3.5: Move needs the run's events; fetch and keep them on open (a
                // timed entry only; offline, a copy kept earlier still serves).
                .task { if model.entry.timing != nil { await actions.loadRunEvents() } }
                .onChange(of: actions.isOpenHere, initial: true) { _, open in
                    if open { environment.router.replaceTop(with: .run(ref)) }
                }
                // A queued remove, move or flag holds Edit times back until its ack (saving times
                // would void it); the line under the button names it, or the server's update.
                .onChange(of: actions.editTimesHoldMessage, initial: true) { _, message in
                    model.holdMessage = message
                    model.removeQueued = message != nil
                }
                // The entry as the store shows it, as it changes: a timed entry's times (and an
                // open Edit times sheet's staleness), a queued remove's re-projection (A14), or
                // answers changed elsewhere.
                .task {
                    guard let session = environment.session else { return }
                    let entryId = entryId
                    do {
                        for try await entries in store.observeEntries(
                            topicId: model.entry.topicId, refresh: session.refresh.stream())
                        {
                            if let latest = entries.first(where: { $0.entry.id == entryId }) {
                                model.entryChanged(latest.entry)
                                actions.entryChanged(latest)
                                if !latest.isLocalOnly { model.entrySynced() }
                            }
                        }
                    } catch {}
                }
        case .refused:
            EditNotice(
                heading: "This entry was not saved",
                text: "The server refused it. Fix it on the record screen, or discard it from the sync list.",
                tone: .danger, id: "edit.refused"
            ) {
                PrimaryButton("Fix it", icon: .edit, size: .medium) {
                    environment.router.replaceTop(with: .record(ref, fix: entryId.wireString))
                }
                .accessibilityIdentifier("edit.fix")
            }
        case .gone:
            EditNotice(
                heading: "This entry was deleted", text: "It may have been deleted here or on another device.",
                tone: .warn, id: "edit.gone")
        case .missingTopic:
            EditNotice(heading: "Topic not found", text: "It may have been deleted.", tone: .warn, id: "edit.missing")
        case .failed(let message):
            EditNotice(heading: "Could not load this entry", text: message, tone: .danger, id: "edit.failed")
        }
    }

    private func start() async {
        guard let session = environment.session, let store = session.store, let binding = session.binding else {
            switch environment.session?.phase {
            case .noServer: load = .failed("Connect to a server first.")
            case .failed(let message): load = .failed(message)
            default: break  // still starting: wait for the binding
            }
            return
        }
        do {
            let topic: ViewTopic? =
                if let id = ref.id { try await store.topics.topic(id: id) } else {
                    try await store.topics.topic(slug: ref.rawValue)
                }
            guard let topic else {
                load = .missingTopic
                return
            }
            guard let viewEntry = try await store.entries.entry(id: entryId), viewEntry.entry.topicId == topic.id
            else {
                // OQ-14: a run open or finishing here with no entry to show yet is the run's.
                if let run = try await store.runs.localRun(id: entryId), run.topicId == topic.topic.id,
                    run.isOpen || run.status == .finishing
                {
                    environment.router.replaceTop(with: .run(ref))
                } else {
                    load = .gone
                }
                return
            }
            if viewEntry.isLocalOnly, case .failed = viewEntry.syncState {
                load = .refused
                return
            }
            // The entry's own version's questions. The current version's are the topic's, even before
            // its version row has synced.
            let stored = try await store.versions.version(topicId: topic.topic.id, number: viewEntry.entry.version)
            let questions =
                stored?.questions
                ?? (viewEntry.entry.version == topic.topic.currentVersion ? topic.topic.questions : nil)
            guard let questions else {
                load = .failed("Its topic version could not be found.")
                return
            }
            // A refused edit: fixed here, with its errors on the fields (outbox.md §11). The form
            // starts from the entry as it stood before it, plus it: later queued edits stay out.
            var fix: EditFix?
            var problem: String?
            var shown = viewEntry.entry
            if case .failed = viewEntry.syncState {
                let refused = try await store.outbox.items(topicId: topic.topic.id.wireString)
                    .filter { $0.entityId == entryId.wireString && $0.kind == .entryUpdate && $0.state == .failed }
                    .last
                if let refused, let draft = refused.entryUpdateFixDraft(questions: questions),
                    let before = try await store.entries.entry(id: entryId, before: refused.seq)
                {
                    fix = EditFix(draft)
                    shown = before
                } else {
                    problem = viewEntry.lastError?.message ?? "The last change didn’t sync."
                }
            }
            // A timed entry's run version's steps and lap types (labels, badges, and Edit times'
            // choices).
            let timer =
                stored?.timer ?? (viewEntry.entry.version == topic.topic.currentVersion ? topic.topic.timer : nil)
            let steps = timer?.steps ?? []
            let model = EditModel(
                topic: topic.topic, entry: shown, questions: questions,
                localOnly: viewEntry.isLocalOnly, syncProblem: problem, fix: fix, writer: environment.entryWriter,
                toasts: environment.entryToasts, scope: binding.scope, timerSteps: steps,
                timerLapTypes: timer?.laps ?? [], timingWriter: SessionTopicWriter(session: session, binding: binding))
            let actions = EntryActionsModel(
                entry: viewEntry, store: store, refresh: session.refresh, runActions: environment.runActions,
                loadRun: { id, topicId in await session.loadEntryRun(id: id, topicId: topicId) })
            // A remove queued earlier holds Edit times back from the first frame.
            try await actions.readQueuedRemove()
            model.holdMessage = actions.editTimesHoldMessage
            model.removeQueued = actions.holdsEditTimes
            // A Remove or Resume run that wasn't enqueued says so (the PWA's toasts).
            let toasts = environment.entryToasts.center
            actions.onRefused = { message in _ = toasts.show(Toast(message, tone: .danger)) }
            load = .ready(model, EntriesModel.Row(entry: viewEntry, binding: binding), store, actions)
        } catch {
            load = .failed(String(describing: error))
        }
    }
}

/// The edit form: a line about the entry, banners (an older version, a change that didn't sync,
/// a refused save), the answers, Details, and Save changes with Delete beside it. Leaving with
/// unsaved changes asks first.
struct EditView: View {
    @Bindable var model: EditModel
    let row: EntriesModel.Row
    let actions: EntryActionsModel
    /// Opens "Edit all times…" once, when it is first offered (the run may still be syncing).
    var opensTimes = false
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingLeave = false
    @State private var openedTimes = false

    var body: some View {
        FormView(model: model.form) {
            // The entry's own version's steps name its skipped ones (a later version may have
            // renamed or retired them); Edit all times… when the server has the run (timers.md
            // §3.8), beside Resume run above the rows (lap-move.md §4.3).
            EntryTimingSection(
                timing: actions.timing(over: model.entry), stepLabels: stepLabels, lapTypes: model.timerLapTypes,
                onEdit: editTimes,
                onEditEnd: editTimes.map { _ in { (i: Int) in model.openTimingEditor(focus: .segmentEnd(i)) } },
                showsStatus: true, editUnavailable: model.timingEditUnavailable, actions: actions, showsResume: true)
            EntryDetailsSection(model: model, idPrefix: "edit")
            deleteSection
        }
        // `?times=1` (the entries list's "Edit times", the stop toast's "Adjust times"): the sheet
        // opens once Edit all times… is offered, which for a run that has just stopped is when it
        // syncs; never over a queued remove, whichever of this and the screen's hold is seen first.
        .onChange(
            of: model.entry.timing != nil && model.timingEditUnavailable == nil && !actions.holdsEditTimes,
            initial: true
        ) { _, offered in
            guard opensTimes, offered, !openedTimes else { return }
            openedTimes = true
            model.openTimingEditor()
        }
        .sheet(
            isPresented: Binding(
                get: { model.timingEditor != nil },
                set: { if !$0 && model.timingEditor?.isSaving != true { model.timingEditor = nil } })
        ) {
            if let editor = model.timingEditor {
                TimingEditorSheet(
                    editor: editor, save: { Task { await model.saveTiming() } }, cancel: { model.timingEditor = nil })
            }
        }
        .disabled(model.isSaving || model.isDeleted)
        .safeAreaInset(edge: .top, spacing: 0) { banners }
        // Save: a sticky bar, or in the keyboard's toolbar while it is up (FORM's shared bar).
        .formSaveBar(
            model.isFixing ? "Save again" : "Save changes", identifier: "edit.save",
            isSaving: model.isSaving,
            onBarHeight: { environment.toastBottomInset = $0 + 8 }, save: save
        )
        .qrPaperBackground()
        .navigationTitle("Edit entry")
        .navigationBarTitleDisplayMode(.inline)
        // As on the record screen: the system's back button (and its edge and content swipes) while
        // nothing has changed; once something has, a guarded back that asks first, and UIKit turns
        // the swipes off with the system button hidden (iOS 27 gives no content swipe to a screen
        // whose back button is hidden, so the system button stays when it can).
        .navigationBarBackButtonHidden(model.hasUnsavedChanges)
        .toolbar {
            if model.hasUnsavedChanges {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: leave) {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .accessibilityIdentifier("edit.back")
                }
            }
        }
        .accessibilityAction(.escape, leave)
        .alert("Discard your changes?", isPresented: $confirmingLeave) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep editing", role: .cancel) {}
        } message: {
            Text("Your changes to this entry haven’t been saved.")
        }
        .onDisappear { environment.toastBottomInset = 8 }
    }

    @ViewBuilder private var banners: some View {
        VStack(spacing: 0) {
            EntryLine(entry: model.entry)
            if model.isFixing {
                Banner(
                    title: "This change was not saved",
                    text: model.fixMessage.map {
                        "The server said: \($0). Correct it and save again, or discard it from the sync list."
                    } ?? "The server refused it. Correct it and save again, or discard it from the sync list.",
                    tone: .info
                )
                .accessibilityIdentifier("edit.fixBanner")
                // Why the screen opened in fix mode, read first (a11y E3).
                .qrAnnouncesError(model.fixMessage ?? "This change was not saved")
            }
            if let message = model.errorMessage {
                Banner(
                    title: model.isDeleted ? message : "Not saved", text: model.isDeleted ? nil : message, tone: .danger
                )
                .accessibilityIdentifier("edit.error")
                // VoiceOver moves to it, so a failed save is heard at once (a11y E3, X2).
                .qrAnnouncesError(message)
            } else if let problem = model.syncProblem {
                Banner(title: "The last change didn’t sync", text: problem, tone: .warn)
                    .accessibilityIdentifier("edit.syncProblem")
            }
            if model.changedElsewhere != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Banner(
                        title: "This entry changed elsewhere",
                        text: "Your edits below are kept. Reload shows the latest answers and notes and discards them.",
                        tone: .warn)
                    Button("Reload") { model.reloadChangedEntry() }
                        .buttonStyle(.bordered)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                        .accessibilityIdentifier("edit.reloadChanged")
                }
                .background(QuickrTone.warn.background)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("edit.changedElsewhere")
            }
            if model.isOutdated {
                Banner(
                    title: "Logged against version \(model.entry.version)",
                    text: "Validated with that version’s questions so historic answers stay consistent.", tone: .info
                )
                .accessibilityIdentifier("edit.outdated")
            }
        }
    }

    /// Delete, at the end of the form in a section of its own (the iOS edit-screen pattern; the
    /// PWA has it beside Save). No confirm: the entry goes now and an Undo toast holds the delete
    /// back (the PWA's flow).
    private var deleteSection: some View {
        // A tap, not a Button: a tap never fires once the finger has moved, so a swipe back that
        // unsaved changes blocked can't end on this full-width row and delete the entry; and it
        // takes no drag away from the system's swipe back.
        Label("Delete Entry", systemImage: "trash")
            .font(.qr(.callout))
            .foregroundStyle(.qr.danger)
            .frame(maxWidth: .infinity, minHeight: QuickrMetrics.tapTarget)
            .padding(.vertical, 4)
            .qrCard()
            .contentShape(Rectangle())
            .onTapGesture(perform: delete)
            .padding(.top, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Delete entry")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { delete() }
            .accessibilityIdentifier("edit.delete")
    }

    private var stepLabels: [String: String] {
        var labels: [String: String] = [:]
        for step in model.timerSteps where labels[step.key] == nil { labels[step.key] = step.label }
        return labels
    }

    /// Edit times, when it can be offered.
    private var editTimes: (() -> Void)? {
        guard model.timingEditUnavailable == nil else { return nil }
        let model = model
        return { model.openTimingEditor() }
    }

    private func delete() {
        guard !model.isSaving, !model.isDeleted else { return }
        dismiss()
        let deleter = EntryDeleter(environment: environment)
        let row = row
        Task { await deleter.delete(row) }
    }

    private func save() {
        Task {
            if await model.save() == .leave { dismiss() }
        }
    }

    /// Back: straight away when nothing changed, else asks first.
    private func leave() {
        if model.hasUnsavedChanges { confirmingLeave = true } else { dismiss() }
    }
}

/// "v2 · iOS · logged 12 Oct 2026 at 08:00".
private struct EntryLine: View {
    let entry: Entry

    var body: some View {
        HStack(spacing: 6) {
            QuickrBadge("v\(entry.version)")
            if entry.channel != .ui { QuickrBadge(channel, tone: entry.channel == .ios ? .info : .neutral) }
            Text("logged \(entry.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.qr(.subheadline))
                .foregroundStyle(.qr.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.qr.paper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("edit.entryLine")
    }

    private var channel: String {
        switch entry.channel {
        case .ui: "Web"
        case .api: "API"
        case .mcp: "MCP"
        case .ios: "iOS"
        }
    }
}

private struct Banner: View {
    let title: String
    let text: String?
    let tone: QuickrTone

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.qr(.callout))
            if let text { Text(text).font(.qr(.subheadline)).fixedSize(horizontal: false, vertical: true) }
        }
        .foregroundStyle(tone.foreground)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.background)
        .accessibilityElement(children: .combine)
    }
}

private struct EditNotice<Action: View>: View {
    let heading: String
    let text: String
    let tone: QuickrTone
    let id: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: 12) {
            Text(heading).font(.qr(.title)).foregroundStyle(tone.foreground).multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.qr(.body))
                .foregroundStyle(.qr.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            action
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .qrPaperBackground()
        .navigationTitle("Edit entry")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }
}

extension EditNotice where Action == EmptyView {
    init(heading: String, text: String, tone: QuickrTone, id: String) {
        self.init(heading: heading, text: text, tone: tone, id: id) { EmptyView() }
    }
}

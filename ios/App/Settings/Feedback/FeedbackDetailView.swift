import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI
import UIKit

/// One feedback item in full (feedback.md §12.3), from any source: the source and kind, the status,
/// the comment, the screenshots (tap for full screen), a crash's log, the triage note and issue
/// link (editable, as on the PWA), and the metadata.
struct FeedbackDetailView: View {
    let session: AppSession
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var model: FeedbackDetailModel
    /// The bound server's service when the screen opened: another server never gets its PATCH.
    private let service: FeedbackService?
    private let binding: AppSession.Binding?
    @State private var viewing: ViewedScreenshot?
    @State private var noteDraft = ""
    @State private var issueDraft = ""
    /// Whether the drafts hold the loaded triage (the list's basics have none).
    @State private var draftsLoaded = false
    @FocusState private var focused: TriageField?

    private enum TriageField: Hashable { case note, issueURL }

    private struct ViewedScreenshot: Identifiable {
        var index: Int
        var id: Int { index }
    }

    init(session: AppSession, item: Feedback, onUpdate: @escaping @MainActor (Feedback) -> Void) {
        self.session = session
        let service = session.feedback
        self.service = service
        binding = session.binding
        _model = State(
            initialValue: FeedbackDetailModel(id: item.id, item: item, service: { service }, onUpdate: onUpdate))
    }

    var body: some View {
        List {
            if let item = model.item {
                statusSection(item)
                if let error = model.error, item.comment == nil { failure(error) }
                commentSection(item)
                screenshotsSection(item)
                crashLogSection(item)
                triageSection(item)
                metadataSection(item)
            } else if let error = model.error {
                failure(error)
            }
        }
        .listStyle(.insetGrouped)
        .tint(.qr.accentStrong)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .qrPaperBackground()
        .navigationTitle(model.item?.kind == .crash ? "Crash" : "Feedback")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("feedback.detail")
        .refreshable { await model.load() }
        .task { await model.load() }
        // Another server (or a reset): this item belongs to the old one.
        .onChange(of: model.item?.triage) { old, new in reconcile(old, new) }
        .onChange(of: session.binding) { _, now in if now != binding { dismiss() } }
        .fullScreenCover(item: $viewing) { shot in
            if let service = service {
                FeedbackScreenshotViewer(service: service, feedbackId: model.id, index: shot.index)
            }
        }
    }

    // MARK: - Sections

    private func statusSection(_ item: Feedback) -> some View {
        Section {
            Picker(selection: statusBinding) {
                ForEach(FeedbackStatus.allCases) { Text($0.label).tag($0) }
            } label: {
                HStack(spacing: 8) {
                    Text("Status")
                    if model.isSaving { ProgressView().accessibilityIdentifier("feedback.status.saving") }
                }
            }
            .pickerStyle(.menu)
            .disabled(model.isSaving || service == nil)
            .accessibilityIdentifier("feedback.status")
            LabeledContent("Submitted") {
                Text(item.submittedAt.formatted(date: .abbreviated, time: .shortened))
            }
        } header: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    FeedbackSourceChip(source: item.source)
                    QuickrBadge(item.kind.label, tone: item.kind == .crash ? .danger : .neutral)
                }
                Text(item.summary.isEmpty ? "No comment" : item.summary).textCase(nil).lineLimit(2)
            }
            .textCase(nil)
            .padding(.bottom, 4)
        }
    }

    private var statusBinding: Binding<FeedbackStatus> {
        Binding(
            get: { model.item?.status ?? .new },
            set: { status in
                Task {
                    if let message = await model.setStatus(status) {
                        _ = environment.toasts.show(
                            Toast("Couldn’t change the status", message: message, tone: .danger))
                    }
                }
            })
    }

    @ViewBuilder
    private func commentSection(_ item: Feedback) -> some View {
        if let comment = item.comment {
            Section("Comment") {
                Text(comment.text ?? "No comment")
                    .font(.qr(.body))
                    .foregroundStyle(comment.text == nil ? Color.qr.muted : Color.qr.ink)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("feedback.comment")
            }
        }
    }

    @ViewBuilder
    private func screenshotsSection(_ item: Feedback) -> some View {
        if let screenshots = item.screenshots, !screenshots.isEmpty {
            Section("Screenshots") {
                ForEach(screenshots) { shot in
                    if shot.available, let service = service {
                        Button {
                            viewing = ViewedScreenshot(index: shot.index)
                        } label: {
                            FeedbackScreenshotView(service: service, feedbackId: item.id, index: shot.index)
                                .aspectRatio(aspect(shot), contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Screenshot \(shot.index + 1)")
                        .accessibilityHint("Opens it full screen")
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                    } else {
                        Label {
                            Text("Screenshot \(shot.index + 1): \(unavailable(shot.error))")
                                .font(.qr(.subheadline))
                        } icon: {
                            QIcon.alert.view(size: 16).foregroundStyle(.qr.warn)
                        }
                        .accessibilityIdentifier("feedback.screenshot.\(shot.index).unavailable")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func crashLogSection(_ item: Feedback) -> some View {
        if item.kind == .crash, let log = item.crashLog {
            Section {
                if let text = log.text {
                    DisclosureGroup {
                        Text(text)
                            .font(.qr(.monoCaption))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("feedback.crashLog.text")
                        if log.truncated {
                            Text("Truncated: the log was longer than trackR keeps.")
                                .font(.qr(.footnote)).foregroundStyle(.qr.muted)
                        }
                    } label: {
                        // On the label only: on the group it would replace the log text's id.
                        Text("Crash log").accessibilityIdentifier("feedback.crashLog")
                    }
                    Button {
                        UIPasteboard.general.string = text
                        _ = environment.toasts.show(Toast("Crash log copied", tone: .ok))
                    } label: {
                        Label("Copy crash log", systemImage: "doc.on.doc")
                    }
                    .accessibilityIdentifier("feedback.crashLog.copy")
                } else {
                    Text("Apple no longer has this crash log.")
                        .font(.qr(.subheadline)).foregroundStyle(.qr.muted)
                }
            }
        }
    }

    /// The note and issue link, saved together (one PATCH, only what changed). The link is only
    /// ever set here, by hand.
    @ViewBuilder
    private func triageSection(_ item: Feedback) -> some View {
        if let triage = item.triage {
            let change = model.triageChange(note: noteDraft, issueURL: issueDraft)
            Section {
                TextField("Note", text: $noteDraft, axis: .vertical)
                    .lineLimit(3...8)
                    .font(.qr(.body))
                    .focused($focused, equals: .note)
                    .disabled(model.isSaving)
                    .onChange(of: noteDraft) { _, text in
                        // The server's limit counts code points, as `String.unicodeScalars` does.
                        let scalars = text.unicodeScalars
                        if scalars.count > FeedbackUpdateDTO.maxNoteLength {
                            noteDraft = String(
                                String.UnicodeScalarView(scalars.prefix(FeedbackUpdateDTO.maxNoteLength)))
                        }
                    }
                    .accessibilityIdentifier("feedback.note")
                TextField("Issue URL (https://…)", text: $issueDraft)
                    .font(.qr(.body))
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .issueURL)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("feedback.issueURL")
                if change == .invalidIssueURL {
                    Text(FeedbackDetailModel.invalidIssueURLMessage)
                        .font(.qr(.footnote)).foregroundStyle(.qr.danger)
                        .accessibilityIdentifier("feedback.issueURL.error")
                }
                if let issue = triage.issueURL, let url = URL(string: issue) {
                    Link(destination: url) { Label("Open the issue", systemImage: "link") }
                        .accessibilityIdentifier("feedback.issue")
                }
                Button {
                    Task { await saveTriage() }
                } label: {
                    HStack {
                        Text("Save")
                        if model.isSaving { ProgressView() }
                    }
                }
                .disabled(model.isSaving || service == nil || !isChange(change))
                .accessibilityIdentifier("feedback.triage.save")
            } header: {
                Text("Triage")
            }
            .onAppear { if !draftsLoaded { resetDrafts(triage) } }
        }
    }

    /// The stored triage changed (a load, a status change's answer, a save, a rollback): a field
    /// still showing the old stored value follows the new one; one the reader edited keeps the
    /// edit. So a failed save shows the rolled-back values, and a refresh never leaves a clean
    /// field stale (where saving another field would overwrite the newer value).
    private func reconcile(_ old: Feedback.Triage?, _ new: Feedback.Triage?) {
        guard draftsLoaded else { return resetDrafts(new) }
        guard let new else { return }
        if noteDraft == (old?.note ?? "") { noteDraft = new.note ?? "" }
        if issueDraft == (old?.issueURL ?? "") { issueDraft = new.issueURL ?? "" }
    }

    private func isChange(_ change: FeedbackDetailModel.TriageChange) -> Bool {
        if case .change = change { return true }
        return false
    }

    private func resetDrafts(_ triage: Feedback.Triage?) {
        noteDraft = triage?.note ?? ""
        issueDraft = triage?.issueURL ?? ""
        draftsLoaded = triage != nil
    }

    private func saveTriage() async {
        focused = nil
        if let message = await model.saveTriage(note: noteDraft, issueURL: issueDraft) {
            _ = environment.toasts.show(Toast("Couldn’t save", message: message, tone: .danger))
        } else {
            // The saved values become the form's (the server trims the link).
            resetDrafts(model.item?.triage)
            _ = environment.toasts.show(Toast("Feedback saved", tone: .ok))
        }
    }

    @ViewBuilder
    private func metadataSection(_ item: Feedback) -> some View {
        let rows = FeedbackMetadata.rows(item)
        if !rows.isEmpty {
            Section("Details") {
                ForEach(rows, id: \.label) { row in
                    LabeledContent(row.label) {
                        Text(row.value).multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func failure(_ error: FeedbackService.Failure) -> some View {
        Section {
            EmptyStateView(
                icon: error == .offline ? .cloudOff : .alert,
                title: error == .offline ? "You’re offline" : "Couldn’t load this feedback", message: error.message,
                identifier: "feedback.detail.failed"
            ) {
                PrimaryButton("Try again", icon: .sync, size: .medium) { Task { await model.load() } }
            }
        }
        .listRowBackground(Color.clear)
    }

    // MARK: - Helpers

    private func aspect(_ shot: Feedback.Screenshot) -> CGFloat {
        guard let width = shot.width, let height = shot.height, width > 0, height > 0 else { return 9.0 / 19.5 }
        return CGFloat(width) / CGFloat(height)
    }

    private func unavailable(_ error: FeedbackScreenshotError?) -> String {
        switch error {
        case .tooLarge: "too large to keep"
        case .unsupportedType: "not an image type trackR keeps"
        case .downloadFailed: "not downloaded yet (trackR retries)"
        case nil: "not available"
        }
    }
}

/// The detail's "Details" rows: only what is known.
enum FeedbackMetadata {
    struct Row: Hashable {
        var label: String
        var value: String
    }

    static func rows(_ item: Feedback) -> [Row] {
        var rows: [Row] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { rows.append(Row(label: label, value: value)) }
        }
        add("Reporter", item.reporter?.displayName)
        if let email = item.reporter?.email, email != item.reporter?.displayName { add("Email", email) }
        add("Build", item.build?.label)
        add("Bundle", item.build?.bundleId)
        if let device = item.device {
            add("Device", [device.model, device.family].compactMap { $0 }.joined(separator: " · "))
            add("OS", [device.platform, device.osVersion].compactMap { $0 }.joined(separator: " "))
            add("Locale", [device.locale, device.timeZone].compactMap { $0 }.joined(separator: " · "))
            add("Connection", device.connectionType)
            add("Battery", device.batteryPercent.map { "\($0)%" })
            add("Uptime", device.appUptimeMs.map(uptime))
            if let free = device.diskBytesAvailable, let total = device.diskBytesTotal {
                add("Disk", "\(bytes(free)) free of \(bytes(total))")
            }
            if let width = device.screenWidthPt, let height = device.screenHeightPt {
                add("Screen", "\(width) × \(height) pt")
            }
            add("Watch", device.pairedAppleWatch)
        }
        if let ingest = item.ingest {
            add("Received", ingest.receivedAt.formatted(date: .abbreviated, time: .shortened))
            if ingest.ingestState != .complete {
                add(
                    "Import",
                    [ingest.ingestState.rawValue.capitalized, ingest.ingestError].compactMap { $0 }.joined(
                        separator: ": "))
            }
        }
        return rows
    }

    private static func uptime(_ ms: Int) -> String {
        Duration.milliseconds(ms).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    private static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
}

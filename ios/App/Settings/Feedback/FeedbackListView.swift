import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// Settings ▸ Feedback (feedback.md §12.3): feedback from every source, newest first, with a status filter
/// in the toolbar. The next page loads when the last row appears. Online only.
struct FeedbackListView: View {
    let session: AppSession
    @State private var model: FeedbackListModel?
    @State private var modelBinding: AppSession.Binding?
    /// The pull to refresh in flight. Unstructured, so SwiftUI updating the view doesn't cancel it.
    @State private var refreshing: Task<Void, Never>?

    var body: some View {
        List {
            if let model { content(model) }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .qrPaperBackground()
        .navigationTitle("Feedback")
        .accessibilityIdentifier("feedback.list")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { filterMenu }
        }
        .refreshable { [weak model] in
            let task = Task { [weak model] in
                guard let model else { return }
                await model.refresh()
            }
            refreshing = task
            await task.value
        }
        .onDisappear { refreshing?.cancel() }
        // Another server (or a reset) is another list.
        .task(id: session.binding) {
            if model == nil || modelBinding != session.binding {
                let service = session.feedback
                model = FeedbackListModel { service }
                modelBinding = session.binding
            }
            if model?.loaded == false { await model?.refresh() }
        }
    }

    @ViewBuilder
    private func content(_ model: FeedbackListModel) -> some View {
        if model.items.isEmpty {
            Section { emptyState(model) }
                .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(model.items) { item in
                    NavigationLink {
                        FeedbackDetailView(session: session, item: item, onUpdate: model.apply)
                    } label: {
                        FeedbackRow(item: item, service: session.feedback)
                    }
                    .accessibilityIdentifier("feedback.row.\(item.id.wireString)")
                    .onAppear {
                        if item.id == model.items.last?.id { Task { await model.loadMore() } }
                    }
                }
            } footer: {
                footer(model)
            }
        }
    }

    @ViewBuilder
    private func emptyState(_ model: FeedbackListModel) -> some View {
        if let error = model.error {
            EmptyStateView(
                icon: error == .offline ? .cloudOff : .alert,
                title: error == .offline ? "You’re offline" : "Couldn’t load feedback", message: error.message,
                identifier: error == .offline ? "feedback.offline" : "feedback.failed"
            ) {
                PrimaryButton("Try again", icon: .sync, size: .medium) { Task { await model.refresh() } }
            }
        } else if model.loaded {
            EmptyStateView(
                icon: .info, title: model.filter == nil ? "No feedback yet" : "No feedback matches",
                message: model.filter == nil
                    ? "Screenshots, comments and crash reports from testers show up here."
                    : "No feedback has the status “\(model.filter?.label ?? "")”.",
                identifier: "feedback.empty")
        } else {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .padding(.vertical, 40)
            .accessibilityIdentifier("feedback.loading")
        }
    }

    @ViewBuilder
    private func footer(_ model: FeedbackListModel) -> some View {
        if let error = model.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(error.message).foregroundStyle(.qr.danger)
                Button("Try again") { Task { model.hasMore ? await model.loadMore() : await model.refresh() } }
                    .font(.qr(.callout))
            }
            .accessibilityIdentifier("feedback.footer.error")
        } else if model.hasMore {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker("Status", selection: filterBinding) {
                Text("All").tag(FeedbackStatus?.none)
                ForEach(FeedbackStatus.allCases) { Text($0.label).tag(FeedbackStatus?.some($0)) }
            }
        } label: {
            Label(model?.filter?.label ?? "All", systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("feedback.filter")
    }

    private var filterBinding: Binding<FeedbackStatus?> {
        Binding(
            get: { model?.filter },
            set: { status in Task { await model?.setFilter(status) } })
    }
}

/// One row: the first screenshot (or a crash symbol), the summary, the status and source chips,
/// the build, the device and when.
private struct FeedbackRow: View {
    let item: Feedback
    let service: FeedbackService?
    @ScaledMetric(relativeTo: .body) private var thumb: CGFloat = 44

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail
                .frame(width: thumb, height: thumb)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.summary.isEmpty ? "No comment" : item.summary)
                    .font(.qr(.label))
                    .foregroundStyle(item.summary.isEmpty ? Color.qr.muted : Color.qr.ink)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    FeedbackStatusBadge(status: item.status)
                    FeedbackSourceChip(source: item.source)
                }
                if let build = item.build?.label {
                    Text(build).font(.qr(.monoCaption)).foregroundStyle(.qr.inkSoft).lineLimit(1)
                }
                Text(meta).font(.qr(.footnote)).foregroundStyle(.qr.muted).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        [item.device?.model, item.submittedAt.formatted(.relative(presentation: .named))]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var thumbnail: some View {
        if let service, let first = item.screenshots?.first(where: \.available) {
            FeedbackScreenshotView(service: service, feedbackId: item.id, index: first.index, contentMode: .fill)
        } else {
            Color.qr.sunken.overlay {
                Image(systemName: item.kind == .crash ? "ladybug" : "text.bubble")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(item.kind == .crash ? Color.qr.danger : Color.qr.muted)
            }
        }
    }
}

/// Where an item came from, as a quiet capsule (the PWA's `SourceChip`): a known source's name, any
/// other id humanised.
struct FeedbackSourceChip: View {
    let source: FeedbackSource

    var body: some View {
        QuickrBadge(source.label, tone: .neutral).accessibilityIdentifier("feedback.source.\(source.rawValue)")
    }
}

/// The status capsule, in the PWA's tones: new accent, triaged info, done ok, won't fix muted.
struct FeedbackStatusBadge: View {
    let status: FeedbackStatus

    var body: some View {
        QuickrBadge(status.label, tone: tone).accessibilityIdentifier("feedback.status.\(status.rawValue)")
    }

    private var tone: QuickrTone {
        switch status {
        case .new: .accent
        case .triaged: .info
        case .done: .ok
        case .wontfix: .neutral
        }
    }
}

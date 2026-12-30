import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI
import UIKit

/// One feedback screenshot, loaded through `FeedbackService` (feedback.md §12.2): not
/// `AsyncImage`, which would send none of the Access headers. A placeholder while it loads, an
/// error state when it can't.
struct FeedbackScreenshotView: View {
    let service: FeedbackService
    let feedbackId: UUID
    let index: Int
    /// `.fill` for the list's thumbnails, `.fit` for the detail.
    var contentMode: ContentMode = .fit

    @State private var phase: Phase = .loading
    /// The screenshot `phase` is for: SwiftUI may reuse this state for another one.
    @State private var shown: String?

    private var key: String { "\(feedbackId.wireString)/\(index)" }

    private enum Phase {
        case loading
        case loaded(UIImage)
        case failed(String)
    }

    var body: some View {
        Group {
            switch phase {
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            case .loading:
                Color.qr.sunken.overlay { ProgressView() }
            case .failed(let message):
                Color.qr.sunken.overlay {
                    QIcon.alert.view(size: 16).foregroundStyle(.qr.muted)
                }
                .accessibilityLabel(message)
            }
        }
        .accessibilityIdentifier("feedback.screenshot.\(index)")
        .task(id: key) { await load(key) }
    }

    private func load(_ key: String) async {
        if shown == key, case .loaded = phase { return }
        shown = key
        if let data = service.cachedScreenshot(id: feedbackId, index: index), let image = UIImage(data: data) {
            phase = .loaded(image)
            return
        }
        phase = .loading
        let result = await service.screenshot(id: feedbackId, index: index)
        // A newer key's task replaced this one: its answer is for another screenshot.
        guard !Task.isCancelled, shown == key else { return }
        switch result {
        case .success(let data):
            if let image = UIImage(data: data) {
                phase = .loaded(image)
            } else {
                phase = .failed("This image can’t be shown on this iPhone.")
            }
        case .failure(let failure):
            phase = .failed(failure.message)
        }
    }
}

/// A screenshot full screen: pinch to zoom, double tap to zoom in or back out.
struct FeedbackScreenshotViewer: View {
    let service: FeedbackService
    let feedbackId: UUID
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical], showsIndicators: false) {
                    FeedbackScreenshotView(service: service, feedbackId: feedbackId, index: index)
                        .frame(width: proxy.size.width * scale, height: proxy.size.height * scale)
                }
                .defaultScrollAnchor(.center)
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(max(settled * $0.magnification, 1), 6) }
                        .onEnded { _ in settled = scale }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.snappy) { scale = scale > 1 ? 1 : 2.5 }
                    settled = scale
                }
            }
            .background(Color.black)
            .navigationTitle("Screenshot \(index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("feedback.viewer.done")
                }
            }
        }
    }
}

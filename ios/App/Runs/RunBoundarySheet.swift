import QuickrCore
import QuickrData
import QuickrUI
import SwiftUI

/// The boundary sheet (`run.boundary`, lap-move.md §4.2, D5): a live table row's "Rest 2 started
/// at 14:02:31", with Move… (`run.boundary.move`: the adjust-time sheet over the boundary's
/// window, shown in place) when the boundary can move, and Remove… (`run.boundary.remove`: the
/// caller's confirm) when it is a lap's. The window is frozen when Move is tapped (§4.1).
struct RunBoundarySheet: View {
    let boundary: RunBoundary
    /// The run as it was when the row was tapped (the preview's segments and pauses).
    let run: LocalRun
    /// The stamp a move made now would get (`LocalRun.backdateNow`), read when Move is tapped.
    let now: () -> Int
    let onMove: (RunMoveTarget, Int) async -> AdjustTimeOutcome
    let onRemove: () -> Void
    let onCancel: () -> Void
    @State private var moving: Moving?

    private struct Moving {
        let target: RunMoveTarget
        let now: Int
    }

    var body: some View {
        if let moving {
            AdjustTimeSheet(
                title: boundary.sheetTitle, subtitle: nil, anchor: moving.target.at,
                range: moving.target.range(now: moving.now), mode: .move, verb: "Move",
                preview: { to in
                    RunMovePreview.boundary(
                        index: boundary.index, at: moving.target.at, to: to, segments: run.state.segments,
                        open: run.state.open, pauses: run.state.pauses, pausedSince: run.state.pausedSince,
                        now: moving.now)
                },
                onConfirm: { await onMove(moving.target, $0) }, onCancel: onCancel)
        } else {
            actions
        }
    }

    private var actions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(boundary.title())
                    .font(.qr(.title))
                    .foregroundStyle(.qr.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("run.boundary.title")
                if let target = boundary.move {
                    Button {
                        moving = Moving(target: target, now: now())
                    } label: {
                        Label(boundary.moveTitle, systemImage: "clock").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.qr(.secondary, size: .large))
                    .accessibilityIdentifier("run.boundary.move")
                }
                if boundary.removeTarget != nil {
                    Button(role: .destructive, action: onRemove) {
                        Label("Remove this lap…", systemImage: "trash").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.qr(.danger, size: .large))
                    .accessibilityHint(RunBoundary.removeMessage)
                    .accessibilityIdentifier("run.boundary.remove")
                }
                Button(action: onCancel) {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.qr(.ghost, size: .large))
                .accessibilityIdentifier("run.boundary.cancel")
            }
            .padding(20)
        }
        .qrPaperBackground()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("run.boundary")
        .presentationDetents([.medium, .large])
    }
}

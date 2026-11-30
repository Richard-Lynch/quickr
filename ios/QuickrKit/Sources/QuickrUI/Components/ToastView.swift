#if os(iOS)
import SwiftUI
import UIKit

/// One toast: an ink card with a tone dot, the message, an optional action (44 pt) and a
/// 44 pt dismiss button. A toast with a secondary action too puts both actions on a row under
/// the message, the secondary first, so the title keeps the width.
public struct ToastView: View {
    let toast: Toast
    let onAction: () -> Void
    let onSecondary: () -> Void
    let onDismiss: () -> Void

    public init(
        _ toast: Toast, onAction: @escaping () -> Void, onSecondary: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void
    ) {
        self.toast = toast
        self.onAction = onAction
        self.onSecondary = onSecondary
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 12) {
                toneIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(toast.title).font(.qr(.sansSemiBold, size: 14, relativeTo: .subheadline))
                    if let message = toast.message {
                        Text(message).font(.qr(.sansRegular, size: 12, relativeTo: .caption)).opacity(0.75)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("toast.text")
                .modifier(magicTap)
                if toast.secondaryAction == nil, let action = toast.action {
                    actionButton(action.label, id: "toast.action", perform: onAction)
                }
                Button(action: onDismiss) {
                    QIcon.x.view(size: 16)
                        .frame(width: QuickrMetrics.tapTarget, height: QuickrMetrics.tapTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(0.6)
                .padding(.trailing, -8)
                .accessibilityLabel("Dismiss \(toast.title)")
                .modifier(magicTap)
            }
            if let secondary = toast.secondaryAction {
                HStack(spacing: 8) {
                    actionButton(secondary.label, id: "toast.secondaryAction", perform: onSecondary)
                    if let action = toast.action {
                        actionButton(action.label, id: "toast.action", perform: onAction)
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .foregroundStyle(.qr.paper)
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: 384)
        .background(Color.qr.ink, in: RoundedRectangle(cornerRadius: QuickrMetrics.chipRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: QuickrMetrics.chipRadius, style: .continuous)
                .strokeBorder(Color.qr.line, lineWidth: 1)
        )
        .qrShadow(.float)
    }

    private func actionButton(_ label: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(label, action: perform)
            .font(.qr(.sansSemiBold, size: 14, relativeTo: .subheadline))
            .padding(.horizontal, 16)
            .frame(minHeight: QuickrMetrics.tapTarget)
            .background(Color.qr.paper.opacity(0.15), in: Capsule())
            .contentShape(Capsule())
            .buttonStyle(QuickrPressStyle())
            .accessibilityIdentifier(id)
            .modifier(magicTap)
    }

    /// While VoiceOver is on one of the toast's elements, a magic tap (two-finger double-tap)
    /// runs its action. Only an actionable toast has it, so play/pause elsewhere is untouched; the
    /// app delegate also catches one from anywhere (audit X1). Focus never moves here by itself:
    /// the announcement says the action is there.
    private var magicTap: ToastMagicTap { ToastMagicTap(action: toast.action == nil ? nil : onAction) }

    private var toneIcon: some View {
        let (icon, color): (QIcon, Color) =
            switch toast.tone {
            case .ok: (.check, .qr.ok)
            case .info: (.info, .qr.info)
            case .danger: (.x, .qr.danger)
            }
        return icon.view(size: 12, weight: .black)
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(color, in: Circle())
    }
}

/// The toast's own magic tap, only when it has an action (a toast's kind never changes, so the
/// branch never changes a live toast's identity).
private struct ToastMagicTap: ViewModifier {
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let action {
            content.accessibilityAction(.magicTap, action)
        } else {
            content
        }
    }
}

private struct ToastHostModifier: ViewModifier {
    let center: ToastCenter
    let bottomInset: CGFloat
    private let voiceOverStatus = NotificationCenter.default.publisher(
        for: UIAccessibility.voiceOverStatusDidChangeNotification)
    @QuickrReduceMotion private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(center)
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    ForEach(center.items) { item in
                        ToastView(
                            item.toast,
                            onAction: { center.performAction(item.id) },
                            onSecondary: { center.performSecondaryAction(item.id) },
                            onDismiss: { center.dismiss(item.id) }
                        )
                        .transition(
                            reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, bottomInset)
                .animation(reduceMotion ? nil : QuickrMotion.rise, value: center.items.map(\.id))
            }
            .onChange(of: center.items.last?.id) { _, id in
                guard let id, let item = center.items.first(where: { $0.id == id }) else { return }
                // High priority: an auto-save closes Record as the toast appears, and the screen
                // change would cut a normal announcement off.
                var announcement = AttributedString(item.toast.announcement)
                announcement.accessibilitySpeechAnnouncementPriority = .high
                AccessibilityNotification.Announcement(announcement).post()
            }
            .onReceive(voiceOverStatus) { _ in center.voiceOverStatusChanged() }
    }
}

extension View {
    /// Shows `center`'s toasts at the bottom (thumb reach), `bottomInset` above the safe area,
    /// and puts `center` in the environment for `@Environment(ToastCenter.self)`.
    public func toastHost(_ center: ToastCenter, bottomInset: CGFloat = 8) -> some View {
        modifier(ToastHostModifier(center: center, bottomInset: bottomInset))
    }
}

private struct ToastPreview: View {
    @State var center = ToastCenter()

    var body: some View {
        VStack(spacing: 12) {
            Button("Logged (undo)") {
                center.show(Toast("Logged Mild", message: "Headache", action: .init("Undo") {}))
            }
            Button("Info") { center.show(Toast("Saved offline", message: "Will sync when back online", tone: .info)) }
            Button("Error") { center.show(Toast("Couldn’t save", tone: .danger)) }
        }
        .buttonStyle(.qr(.secondary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .qrPaperBackground()
        .toastHost(center)
    }
}

#Preview("Toasts") { ToastPreview() }
#endif

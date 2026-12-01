import QuickrUI
import SwiftUI
import UIKit

/// The app icon iOS shows now (themes.md §4.4). The app stores nothing: the system remembers the
/// icon (a reinstall resets it), so this mirrors `UIApplication.alternateIconName`, read again
/// after each change. Shared, so the Settings row and the picker agree.
@MainActor @Observable
final class AppIconSelection {
    static let shared = AppIconSelection()

    /// `alternateIconName`: nil for the primary icon.
    private(set) var alternateName: String? = UIApplication.shared.alternateIconName
    /// A change is in flight; the picker is disabled meanwhile.
    private(set) var changing = false

    /// The current icon, or nil for an alternate this build doesn't list (removed in a later build).
    var current: AppIconInfo? { AppIcons.all.first { $0.alternateName == alternateName } }

    func refresh() { alternateName = UIApplication.shared.alternateIconName }

    /// Changes the icon from a tap (iOS refuses it during launch: NSCocoaErrorDomain 3072). iOS
    /// shows its own "You have changed the icon" alert. Throws iOS's error; the selection then stays.
    func select(_ icon: AppIconInfo) async throws {
        guard !changing else { return }
        changing = true
        defer {
            changing = false
            refresh()
        }
        try await UIApplication.shared.setAlternateIconName(icon.alternateName)
    }
}

/// Settings ▸ Appearance ▸ App icon (themes.md §4.4, §6.1): a grid of the icons' previews, the
/// current one checked. A tap changes the icon at once.
struct AppIconPickerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize
    private let selection = AppIconSelection.shared

    var body: some View {
        let current = selection.current
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(AppIcons.all) { icon in
                    AppIconCard(
                        icon: icon, selected: icon.id == current?.id,
                        caption: icon.id == AppIcons.defaultID ? (current == nil ? "Restore" : "Default") : nil
                    ) {
                        Task { await choose(icon) }
                    }
                }
            }
            .padding(16)
        }
        .disabled(selection.changing)
        .qrPaperBackground()
        .navigationTitle("App icon")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { selection.refresh() }
    }

    /// Three columns; two at accessibility text sizes.
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 2 : 3)
    }

    private func choose(_ icon: AppIconInfo) async {
        guard icon.id != selection.current?.id else { return }
        do {
            try await selection.select(icon)
        } catch {
            _ = environment.toasts.show(
                Toast("Couldn’t change the icon", message: error.localizedDescription, tone: .danger))
        }
    }
}

/// One icon: its preview (the app icon's continuous corners), its name, and "Default" (or
/// "Restore" while iOS shows an icon this build doesn't list).
private struct AppIconCard: View {
    let icon: AppIconInfo
    let selected: Bool
    let caption: String?
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: 8) {
                // The border sits 4 pt outside the icon (a gap, never flush against an icon of the
                // same colour); the badge goes on the bordered frame, outside the icon's clip.
                AppIconPreview(icon: icon, size: 72)
                    .padding(4)
                    .overlay {
                        RoundedRectangle(cornerRadius: AppIconPreview.radius(72) + 4, style: .continuous)
                            .strokeBorder(selected ? Color.qr.accentStrong : .clear, lineWidth: 2)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if selected { SelectedBadge().offset(x: 6, y: 6) }
                    }
                    .padding(.bottom, 6)
                Text(icon.name)
                    .font(.qr(.callout))
                    .foregroundStyle(.qr.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption {
                    Text(caption).font(.qr(.caption)).foregroundStyle(.qr.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        // The caption ("Default", or "Restore" while iOS shows an icon this build doesn't list) is in
        // the label: the card ignores its children.
        .accessibilityLabel(caption.map { "\(icon.name), \($0)" } ?? icon.name)
        .accessibilityHint(icon.blurb)
        // The trait alone: VoiceOver says "Selected" for it, and a value would say it twice.
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("appIcon.\(icon.id)")
    }
}

/// The selected icon's check: an `accent-strong` disc with an `on-accent` check and a paper ring,
/// so it reads on any icon, light or dark.
private struct SelectedBadge: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.qr.onAccent)
            .frame(width: 22, height: 22)
            .background(Color.qr.accentStrong, in: Circle())
            .overlay(Circle().strokeBorder(Color.qr.paper, lineWidth: 2.5))
            .accessibilityHidden(true)
    }
}

/// An icon's preview (`IconPreviews.xcassets`, light and dark), masked like an app icon.
struct AppIconPreview: View {
    let icon: AppIconInfo
    let size: CGFloat

    /// The app icon's corner radius at `size` (iOS's ≈ 22.5%).
    static func radius(_ size: CGFloat) -> CGFloat { size * 0.225 }

    var body: some View {
        Image(icon.previewName)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: Self.radius(size), style: .continuous))
            .accessibilityHidden(true)
    }
}

import QuickrUI
import SwiftUI

/// Settings ▸ Appearance ▸ Theme (themes.md §6.1): a grid of theme cards, each a small mock drawn in
/// that theme for the current colour scheme. A tap applies the theme at once and the screen stays:
/// it repaints in place (§3.1).
struct ThemePickerView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let current = ThemeRuntime.shared.current
        ScrollView {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(ThemeCatalog.all) { theme in
                    ThemeCard(theme: theme, selected: theme.id == current.id, isDefault: theme.id == ThemeCatalog.defaultID) {
                        Task { await environment.setTheme(theme.id) }
                    }
                }
            }
            .padding(16)
        }
        .qrPaperBackground()
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Two adaptive columns; one at accessibility text sizes, so names wrap rather than truncate.
    private var columns: [GridItem] {
        typeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible())]
    }
}

/// One theme: the mock, then its name (and "Default"), with a check and a 2 pt border when selected.
private struct ThemeCard: View {
    let theme: ThemeInfo
    let selected: Bool
    let isDefault: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 10) {
                ThemeMock(palette: QuickrPalette(theme: theme))
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.name).font(.qr(.label)).foregroundStyle(.qr.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if isDefault {
                            Text("Default").font(.qr(.caption)).foregroundStyle(.qr.muted)
                        }
                    }
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.qr(.body))
                            .foregroundStyle(.qr.accentStrong)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
            .background(Color.qr.surface, in: RoundedRectangle(cornerRadius: QuickrMetrics.cardRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: QuickrMetrics.cardRadius, style: .continuous)
                    .strokeBorder(selected ? Color.qr.accentStrong : Color.qr.line, lineWidth: selected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: QuickrMetrics.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        // The caption is in the label: the card ignores its children.
        .accessibilityLabel(isDefault ? "\(theme.name), Default" : theme.name)
        .accessibilityHint(theme.blurb)
        // The trait alone: VoiceOver says "Selected" for it, and a value would say it twice.
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("theme.\(theme.id)")
    }
}

/// A screen in miniature, in `palette`'s theme: paper, a surface tile with an ink title and a muted
/// line, and an accent pill with an on-accent label.
private struct ThemeMock: View {
    let palette: QuickrPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 3).fill(palette.ink).frame(width: 56, height: 7)
                RoundedRectangle(cornerRadius: 3).fill(palette.muted).frame(width: 80, height: 5)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line))
            // The label as a bar, like the tile's lines: real text in a picture of a screen would be
            // read by the Dynamic Type audit and wouldn't scale with the mock.
            RoundedRectangle(cornerRadius: 2).fill(palette.onAccent).frame(width: 30, height: 5)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(palette.accent, in: Capsule())
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.paper, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

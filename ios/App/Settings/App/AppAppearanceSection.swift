import QuickrUI
import SwiftUI
import UIKit

/// Settings ▸ Appearance (themes.md §6.1): the app theme and, where iOS allows alternate icons, the
/// app icon.
struct AppAppearanceSection: View {
    var body: some View {
        Section {
            NavigationLink {
                ThemePickerView()
            } label: {
                ThemeRowLabel(theme: ThemeRuntime.shared.current)
            }
            .accessibilityIdentifier("settings.theme")
            if UIApplication.shared.supportsAlternateIcons {
                NavigationLink {
                    AppIconPickerView()
                } label: {
                    AppIconRowLabel(icon: AppIconSelection.shared.current)
                }
                .accessibilityIdentifier("settings.appIcon")
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text("The theme applies to this iPhone, its widgets and Live Activities.")
        }
    }
}

/// "Theme", then the current theme's swatch (its accent on its paper) and name.
private struct ThemeRowLabel: View {
    let theme: ThemeInfo

    var body: some View {
        HStack(spacing: 10) {
            Text("Theme").font(.qr(.body))
            Spacer(minLength: 8)
            ThemeSwatch(palette: QuickrPalette(theme: theme), size: 20)
            Text(theme.name).font(.qr(.body)).foregroundStyle(.qr.muted)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Theme")
        .accessibilityValue(theme.name)
    }
}

/// "App icon", then the current icon's 28 pt preview and name ("Custom" for an icon this build
/// doesn't list).
private struct AppIconRowLabel: View {
    let icon: AppIconInfo?

    var body: some View {
        HStack(spacing: 10) {
            Text("App icon").font(.qr(.body))
            Spacer(minLength: 8)
            if let icon { AppIconPreview(icon: icon, size: 28) }
            Text(icon?.name ?? "Custom").font(.qr(.body)).foregroundStyle(.qr.muted)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("App icon")
        .accessibilityValue(icon?.name ?? "Custom")
    }
}

/// A theme at a glance: an accent dot on a paper disc, ringed by the line colour.
struct ThemeSwatch: View {
    let palette: QuickrPalette
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(palette.paper)
            .overlay(Circle().fill(palette.accent).padding(size * 0.25))
            .overlay(Circle().strokeBorder(palette.lineStrong, lineWidth: 1))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#if DEBUG
import QuickrUI
import SwiftUI

/// TI's gate (themes.md §7.3): `-QuickrThemeSpike` shows this screen. It holds `@State` (a counter) and
/// a pushed navigation level, and paints tiles in theme tokens; "Next theme" cycles
/// `ThemeRuntime.shared` without persisting. `ThemeSpikeUITests` checks that a theme change repaints
/// the tiles in place (Observation, §3.1) and keeps the counter and the pushed level.
struct ThemeSpikeView: View {
    @State private var path: [Int] = []
    @State private var count = 0

    var body: some View {
        NavigationStack(path: $path) {
            ThemeSpikeLevel(level: 0, count: $count, path: $path)
                .navigationDestination(for: Int.self) { ThemeSpikeLevel(level: $0, count: $count, path: $path) }
        }
    }
}

private struct ThemeSpikeLevel: View {
    let level: Int
    @Binding var count: Int
    @Binding var path: [Int]
    @Environment(\.topicTheme) private var topicTheme

    var body: some View {
        VStack(spacing: 16) {
            Text(ThemeRuntime.shared.current.id)
                .accessibilityIdentifier("spike.theme")
            Text("Level \(level)").accessibilityIdentifier("spike.level")
            HStack(spacing: 12) {
                tile(Color.qr.paper, "spike.paper")
                tile(Color.qr.accent, "spike.accent")
                tile(topicTheme.tint, "spike.topicDefault")
            }
            SpikePrimary()
            Button("Count \(count)") { count += 1 }
                .accessibilityIdentifier("spike.count")
            Button("Push") { path.append(level + 1) }
                .accessibilityIdentifier("spike.push")
            Button("Next theme") {
                let all = ThemeCatalog.all
                let i = all.firstIndex { $0.id == ThemeRuntime.shared.current.id } ?? 0
                ThemeRuntime.shared.set(all[(i + 1) % all.count].id)
            }
            .accessibilityIdentifier("spike.next")
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.qr.sunken)
        .navigationTitle("Theme spike")
    }

    /// A solid 80 pt square: the UI test samples its centre.
    private func tile(_ color: Color, _ id: String) -> some View {
        Rectangle().fill(color).frame(width: 80, height: 80)
            .accessibilityElement().accessibilityIdentifier(id)
    }
}

/// A primary button in a view that reads nothing but the environment: no stored inputs (so its
/// body doesn't re-run with its parent's) and no `.qr` reads, like Home's "Create your first
/// topic". Its fill comes from `\.topicTheme` alone (the branch review's P2).
/// Its accessibility value counts its body's runs, so the test can show the repaint came without
/// one (the button style's own tracked read), not from the parent re-running it.
private struct SpikePrimary: View {
    @MainActor private static var runs = 0

    var body: some View {
        Self.runs += 1
        return PrimaryButton("Primary", size: .medium) {}
            .accessibilityIdentifier("spike.primary")
            .accessibilityValue("body runs \(Self.runs)")
    }
}
#endif

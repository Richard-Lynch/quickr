import Foundation
import Observation
import SwiftUI
import Synchronization

// Not iOS-only, like `TopicTheme`: QuickrDesignTests checks the resolution and the Observation
// tracking on the host. `Color` resolution from the compiled catalogue runs in the iOS Unit plan
// (`ThemeResolutionTests`), since only Xcode compiles asset catalogues.

/// The app theme this process renders with (themes.md §3). Thread-safe; reads are tracked by
/// Observation, so a SwiftUI body that reads a theme token re-renders when it changes, with no
/// `.id` reset and no lost state. The app, the widget extension and the Live Activity each have one,
/// loaded from the App Group defaults (§3.3, §3.4).
public final class ThemeRuntime: Observable, Sendable {
    public static let shared = ThemeRuntime()
    /// The App Group defaults key (the app writes it; the extensions read it).
    public static let defaultsKey = "appTheme"

    private let state: Mutex<ThemeInfo>
    /// Serialises `set`, so its check and its mutation are one step; readers take only `state`, so
    /// an observer's `onChange` can read `current` (it mustn't call `set`).
    private let writer = Mutex(())
    private let registrar = ObservationRegistrar()

    public init(_ id: String = ThemeCatalog.defaultID) {
        state = Mutex(Self.resolve(id))
    }

    /// The current theme.
    public var current: ThemeInfo {
        registrar.access(self, keyPath: \.current)
        return state.withLock { $0 }
    }

    /// Sets the theme: a retired id resolves to its replacement, an unknown one to the default.
    /// Observers are notified only when the resolved theme changes.
    public func set(_ id: String) {
        let info = Self.resolve(id)
        writer.withLock { _ in
            guard state.withLock({ $0.id != info.id }) else { return }
            registrar.withMutation(of: self, keyPath: \.current) {
                state.withLock { $0 = info }
            }
        }
    }

    /// The stored theme, or the default when none is stored.
    public func load(from defaults: UserDefaults) {
        set(defaults.string(forKey: Self.defaultsKey) ?? ThemeCatalog.defaultID)
    }

    /// The theme an id resolves to: itself, its `retired` replacement, else the default.
    public static func resolve(_ id: String) -> ThemeInfo {
        let id = ThemeCatalog.retired[id] ?? id
        return ThemeCatalog.all.first { $0.id == id } ?? defaultTheme
    }

    static let defaultTheme: ThemeInfo = ThemeCatalog.all.first { $0.id == ThemeCatalog.defaultID }!
}

/// The colour for a theme or shared token (themes.md §2.2): `"<theme>/<token>"` in
/// `ThemeColors.xcassets` for the 12 theme tokens, else the name itself (`Colors.xcassets`,
/// `TopicColors.xcassets`).
public enum ThemeTokens {
    static let themed = Set(ThemeCatalog.tokenNames)

    /// The default `theme` reads ``ThemeRuntime/shared``, so a body that calls this re-renders on a
    /// theme change.
    public static func color(_ token: String, theme: ThemeInfo = ThemeRuntime.shared.current) -> Color {
        Color(name(token, theme: theme), bundle: .module)
    }

    /// The colour-set name a token resolves to.
    public static func name(_ token: String, theme: ThemeInfo) -> String {
        themed.contains(token) ? "\(theme.id)/\(token)" : token
    }
}

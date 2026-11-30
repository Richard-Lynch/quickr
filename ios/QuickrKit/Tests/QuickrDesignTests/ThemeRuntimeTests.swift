import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import QuickrUI

/// The app theme runtime (themes.md §3.2): id resolution, persistence, the token names, and the
/// Observation tracking that repaints a SwiftUI body on a theme change. `Color` resolution from the
/// compiled catalogue is `ThemeResolutionTests`' (iOS Unit plan).
///
/// The tests that switch ``ThemeRuntime/shared`` are serialized and put the default back; every
/// other suite builds its colours with an explicit theme, so it never sees the switch.
@Suite(.serialized) struct ThemeRuntimeTests {
    static let defaultID = ThemeCatalog.defaultID
    /// A theme other than the default.
    static let other = ThemeCatalog.all.first { $0.id != ThemeCatalog.defaultID }!.id

    @Test func setResolvesRetiredAndUnknownIds() {
        let runtime = ThemeRuntime()
        #expect(runtime.current.id == Self.defaultID)
        runtime.set(Self.other)
        #expect(runtime.current.id == Self.other)
        runtime.set("no-such-theme")
        #expect(runtime.current.id == Self.defaultID, "an unknown id falls back to the default")
        for (old, replacement) in ThemeCatalog.retired {
            runtime.set(old)
            #expect(runtime.current.id == replacement, "\(old) is retired for \(replacement)")
        }
        #expect(ThemeRuntime.resolve("pine").name == "Pine")
        #expect(ThemeRuntime("garbage").current.id == Self.defaultID)
    }

    @Test func loadReadsTheAppGroupKeyOrTheDefault() throws {
        let suite = "ThemeRuntimeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = ThemeRuntime()
        runtime.set(Self.other)
        runtime.load(from: defaults)
        #expect(runtime.current.id == Self.defaultID, "nothing stored: the default")
        defaults.set(Self.other, forKey: ThemeRuntime.defaultsKey)
        runtime.load(from: defaults)
        #expect(runtime.current.id == Self.other)
        defaults.set("gone", forKey: ThemeRuntime.defaultsKey)
        runtime.load(from: defaults)
        #expect(runtime.current.id == Self.defaultID)
    }

    @Test func themeTokensNameTheThemedFolderOrTheSharedSet() {
        let pine = ThemeRuntime.resolve("pine")
        #expect(ThemeCatalog.tokenNames.count == 12)
        for token in ThemeCatalog.tokenNames {
            #expect(ThemeTokens.name(token, theme: pine) == "pine/\(token)")
        }
        for token in TokenDriftTests.shared + ["topic-teal-tint"] {
            #expect(ThemeTokens.name(token, theme: pine) == token)
        }
    }

    @Test func currentIsTrackedAndNotifiesOnlyOnAChange() {
        let runtime = ThemeRuntime()
        let fired = Mutex(0)
        func track() {
            withObservationTracking { _ = runtime.current } onChange: { fired.withLock { $0 += 1 } }
        }
        track()
        runtime.set(Self.defaultID)
        #expect(fired.withLock { $0 } == 0, "the same theme notifies nobody")
        runtime.set("no-such-theme")
        #expect(fired.withLock { $0 } == 0, "an unknown id that resolves to the current theme neither")
        runtime.set(Self.other)
        #expect(fired.withLock { $0 } == 1)
    }

    // The shared runtime: what `.qr`, `ThemeTokens.color` and `TopicTheme.default` read.

    @Test func aTokenReadIsTrackedThroughTheSharedRuntime() {
        defer { ThemeRuntime.shared.set(Self.defaultID) }
        ThemeRuntime.shared.set(Self.defaultID)
        let fired = Mutex(0)
        withObservationTracking { _ = ThemeTokens.color("accent") } onChange: { fired.withLock { $0 += 1 } }
        ThemeRuntime.shared.set(Self.defaultID)
        #expect(fired.withLock { $0 } == 0)
        ThemeRuntime.shared.set(Self.other)
        #expect(fired.withLock { $0 } == 1, "a body that read a theme token re-renders")
    }

    @Test func theDefaultTopicThemeAndItsChromeFollowTheRuntime() {
        defer { ThemeRuntime.shared.set(Self.defaultID) }
        for id in [Self.defaultID, Self.other] {
            ThemeRuntime.shared.set(id)
            let theme = TopicTheme.default
            #expect(theme.appTheme.id == id)
            #expect(theme.tint == Color("\(id)/accent", bundle: .module))
            #expect(theme.tintSoft == Color("\(id)/accent-soft", bundle: .module))
            #expect(theme.onTint == Color("\(id)/on-accent", bundle: .module))
            let chrome = TopicChrome(theme)
            #expect(chrome.primaryFill(pressed: true) == Color("\(id)/accent-strong", bundle: .module))
            #expect(chrome.onSoft == Color("\(id)/accent-strong", bundle: .module))
        }
        let fired = Mutex(0)
        withObservationTracking { _ = TopicTheme.default } onChange: { fired.withLock { $0 += 1 } }
        ThemeRuntime.shared.set(Self.defaultID)
        #expect(fired.withLock { $0 } == 1, "a body that built the default topic theme re-renders")
    }
}

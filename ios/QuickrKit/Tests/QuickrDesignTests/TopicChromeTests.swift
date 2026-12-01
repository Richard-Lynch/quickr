import QuickrCore
import SwiftUI
import Testing

@testable import QuickrUI

/// T2-WIRE: the chrome the tile, primary buttons, widgets and the Live Activity draw from a topic's
/// theme (appearance.md §6). The default theme is the accent tokens they drew before themes (§4.3).
@Suite struct TopicChromeTests {
    static func token(_ name: String) -> Color { Color(name, bundle: .module) }
    /// Built with an explicit app theme throughout: `ThemeRuntimeTests` switches the shared runtime.
    static let pine = ThemeRuntime.resolve("pine")

    @Test func theDefaultThemeIsTheAccentChrome() {
        for theme in [
            TopicTheme(appearance: nil, name: "", appTheme: Self.pine),
            TopicTheme(appearance: .init(icon: .emoji("🚿"), tags: ["Home"]), name: "Bath", appTheme: Self.pine),
        ] {
            let chrome = TopicChrome(theme)
            #expect(chrome.primaryFill() == Self.token("pine/accent"))
            #expect(chrome.primaryFill(pressed: true) == Self.token("pine/accent-strong"))
            #expect(chrome.onPrimary == Self.token("pine/on-accent"))
            #expect(chrome.softFill == Self.token("pine/accent-soft"))
            #expect(chrome.onSoft == Self.token("pine/accent-strong"))
            #expect(chrome.bar == Self.token("pine/accent"))
            #expect(chrome.showsBar(isDue: true))
            #expect(!chrome.showsBar(isDue: false), "no bar at rest without a colour")
            #expect(chrome.border(isDue: false) == nil)
            #expect(chrome.border(isDue: true) == Self.token("pine/accent").opacity(0.45))
        }
    }

    /// The primary's label is the fill's paired on-colour in every app theme (themes.md §2.4's
    /// `on-accent` on `accent`), which the Live Activity's primary draws (`RunActivityTheme`).
    @Test func thePrimaryLabelIsTheFillsPairedOnColour() {
        for id in ["cobalt", "pine", "signal", "volt"] {
            let chrome = TopicChrome(TopicTheme(appearance: nil, name: "", appTheme: ThemeRuntime.resolve(id)))
            #expect(chrome.primaryFill() == Self.token("\(id)/accent"), "\(id) fill")
            #expect(chrome.primaryFill(pressed: true) == Self.token("\(id)/accent-strong"), "\(id) pressed")
            #expect(chrome.onPrimary == Self.token("\(id)/on-accent"), "\(id) label")
        }
        let teal = TopicChrome(TopicTheme(appearance: .init(color: .teal), name: "Water", appTheme: Self.pine))
        #expect(teal.primaryFill() == Self.token("topic-teal-tint"))
        #expect(teal.onPrimary == Self.token("topic-teal-on"))
    }

    @Test func aColouredThemeFillsWithItsTint() {
        let theme = TopicTheme(appearance: .init(color: .teal), name: "Water", appTheme: Self.pine)
        let chrome = TopicChrome(theme)
        #expect(chrome.primaryFill() == Self.token("topic-teal-tint"))
        #expect(chrome.primaryFill(pressed: true) == Self.token("topic-teal-tint").opacity(0.85))
        #expect(chrome.onPrimary == Self.token("topic-teal-on"))
        #expect(chrome.softFill == Self.token("topic-teal-soft"))
        #expect(chrome.onSoft == Self.token("pine/ink"), "text on tintSoft is the app theme's ink (§4.3)")
        #expect(chrome.bar == Self.token("topic-teal-tint"))
        #expect(chrome.showsBar(isDue: false), "a coloured tile shows its bar at rest")
        #expect(chrome.border(isDue: true) == Self.token("topic-teal-tint").opacity(0.45))
    }

    @Test func theGlyphFallsBackToTheInitialOnlyWithAColour() {
        #expect(TopicChrome(TopicTheme(appearance: nil, name: "Mood")).glyph == nil)
        #expect(TopicChrome(TopicTheme(appearance: .init(icon: .emoji("🙂")), name: "Mood")).glyph == .emoji("🙂"))
        #expect(TopicChrome(TopicTheme(appearance: .init(color: .blue), name: "Mood")).glyph == .initial("M"))
        #expect(
            TopicChrome(TopicTheme(appearance: .init(color: .blue, icon: .emoji("🙂")), name: "Mood")).glyph
                == .emoji("🙂"))
    }
}

/// A tile's tag chips (appearance.md §5): three, then "+N".
@Suite struct TileTagsTests {
    @Test func atMostThreeChipsThenTheRestAsPlusN() {
        let none = TileTags([])
        #expect(none.shown.isEmpty && none.moreLabel == nil)
        let three = TileTags(["Health", "Daily", "Home"])
        #expect(three.shown == ["Health", "Daily", "Home"])
        #expect(three.moreLabel == nil)
        #expect(three.spokenLabel == "Tags: Health, Daily, Home")
        let five = TileTags(["Health", "Daily", "Home", "Evening", "Gym"])
        #expect(five.shown == ["Health", "Daily", "Home"], "the stored order")
        #expect(five.more == 2)
        #expect(five.moreLabel == "+2")
        #expect(five.spokenLabel == "Tags: Health, Daily, Home, and 2 more")
    }
}

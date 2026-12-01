import Foundation
import Testing

/// The shared colour tokens (themes.md §2.2: the state colours and the chart series, which no theme
/// changes) must match the PWA's in `frontend/src/index.css`, light and dark, and are all
/// `Colors.xcassets` holds. The 12 theme tokens are generated from `shared/themes.json` into
/// `ThemeColors.xcassets` and checked by `ThemeCatalogTests`; this test ignores any still in
/// `index.css`, so it passes before and after the PWA's theme WP.
@Suite(.timeLimit(.minutes(2))) struct TokenDriftTests {
    static let repo = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardized
    static let catalog = repo.appending(path: "ios/QuickrKit/Sources/QuickrUI/Resources/Colors.xcassets")

    /// The 14 shared tokens, by their CSS names (`QuickrPalette.sharedTokenNames` on iOS).
    static let shared = [
        "ok", "ok-soft", "warn", "warn-soft", "danger", "danger-soft", "info", "info-soft",
        "series-1", "series-2", "series-3", "series-4", "series-5", "series-6",
    ]

    @Test func sharedColorSetsMatchIndexCSS() throws {
        let css = try String(contentsOf: Self.repo.appending(path: "frontend/src/index.css"), encoding: .utf8)
        let darkStart = try #require(css.range(of: "@media (prefers-color-scheme: dark)"))
        let light = Self.tokens(in: String(css[..<darkStart.lowerBound]))
        let dark = Self.tokens(in: String(css[darkStart.lowerBound...]))

        let sets = try FileManager.default.contentsOfDirectory(atPath: Self.catalog.path())
            .filter { $0.hasSuffix(".colorset") }
            .map { String($0.dropLast(".colorset".count)) }
        #expect(Set(sets) == Set(Self.shared), "Colors.xcassets holds exactly the 14 shared tokens")
        #expect(sets.count == 14)

        for name in Self.shared {
            let (any, darkHex) = try Self.colorSet(name)
            #expect(light[name] != nil, "\(name) missing from index.css (light)")
            #expect(dark[name] != nil, "\(name) missing from index.css (dark)")
            #expect(any == light[name], "\(name) light")
            #expect(darkHex == dark[name], "\(name) dark")
        }
    }

    /// `--color-name: #rrggbb;` pairs.
    static func tokens(in css: String) -> [String: String] {
        var out: [String: String] = [:]
        for match in css.matches(of: /--color-([a-z0-9-]+):\s*(#[0-9a-f]{6});/) {
            out[String(match.1)] = String(match.2)
        }
        return out
    }

    /// The any-appearance and dark hex values of one colour set (`TopicThemeTests` reads
    /// `TopicColors.xcassets` with it).
    static func colorSet(_ name: String, in catalog: URL = catalog) throws -> (String, String) {
        struct ColorSet: Decodable {
            struct Entry: Decodable {
                struct Appearance: Decodable { let value: String }
                struct Color: Decodable { let components: [String: String] }
                let appearances: [Appearance]?
                let color: Color
            }
            let colors: [Entry]
        }
        let data = try Data(contentsOf: catalog.appending(path: "\(name).colorset/Contents.json"))
        let entries = try JSONDecoder().decode(ColorSet.self, from: data).colors
        func hex(_ e: ColorSet.Entry) -> String {
            "#"
                + ["red", "green", "blue"].map { e.color.components[$0, default: ""].dropFirst(2).lowercased() }
                .joined()
        }
        let any = try #require(entries.first { $0.appearances == nil })
        let dark = try #require(entries.first { $0.appearances?.first?.value == "dark" })
        return (hex(any), hex(dark))
    }
}

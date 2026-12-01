import CoreGraphics
import Foundation
import QuickrCore
import QuickrUI
import SwiftUI
import Testing

/// The theme tokens resolve from the compiled bundle (themes.md §7.3 TI): every theme's 12 tokens,
/// named `"<theme>/<token>"` in the namespaced `ThemeColors.xcassets`, give the colours in
/// `shared/fixtures/theme-vectors.json`, light and dark. Only Xcode compiles asset catalogues, so
/// this runs in the iOS Unit plan, not on the host (`ThemeCatalogTests` checks the catalogue's JSON).
@Suite struct ThemeResolutionTests {
    struct Vectors: Decodable {
        struct Theme: Decodable {
            let id: String
            let light: [String: String]
            let dark: [String: String]
        }
        let themes: [Theme]
    }

    static let vectors: Vectors = {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../shared/fixtures/theme-vectors.json").standardized
        return try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }()

    static func environment(_ scheme: ColorScheme) -> EnvironmentValues {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return environment
    }

    /// `#rrggbb` in sRGB (gamma-encoded), or nil when the colour didn't resolve to one.
    static func hex(_ color: Color, _ scheme: ColorScheme) -> String? {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard
            let cg = color.resolve(in: environment(scheme)).cgColor
                .converted(to: srgb, intent: .defaultIntent, options: nil),
            let c = cg.components, c.count >= 3
        else { return nil }
        let v = c.prefix(3).map { Int(($0 * 255).rounded()) }
        return String(format: "#%02x%02x%02x", v[0], v[1], v[2])
    }

    @Test func everyThemeTokenResolvesToTheVectors() throws {
        #expect(Self.vectors.themes.map(\.id) == ThemeCatalog.all.map(\.id))
        for theme in Self.vectors.themes {
            let info = try #require(ThemeCatalog.all.first { $0.id == theme.id })
            for token in ThemeCatalog.tokenNames {
                for (scheme, values) in [(ColorScheme.light, theme.light), (.dark, theme.dark)] {
                    let got = Self.hex(ThemeTokens.color(token, theme: info), scheme)
                    #expect(got == values[token], "\(theme.id)/\(token) \(scheme)")
                }
            }
        }
    }

    @Test func thePaletteDrawsTheThemeItIsGiven() throws {
        let pine = try #require(ThemeCatalog.all.first { $0.id == "pine" })
        let vectors = try #require(Self.vectors.themes.first { $0.id == "pine" })
        let palette = QuickrPalette(theme: pine)
        #expect(Self.hex(palette.accent, .light) == vectors.light["accent"])
        #expect(Self.hex(palette.paper, .dark) == vectors.dark["paper"])
        #expect(Self.hex(palette.accentStrong, .dark) == vectors.dark["accent-strong"])
    }

    /// The Live Activity's primary (`RunActivityTheme`): its label against its fill passes AA in
    /// every theme, light and dark, untinted and pressed, and for a few topic colours.
    @Test func theLiveActivityPrimaryLabelReadsOnItsFill() throws {
        var themes: [TopicTheme] = ThemeCatalog.all.map { TopicTheme(appearance: nil, name: "", appTheme: $0) }
        for color in [ColorName.teal, .green, .amber] {
            themes.append(TopicTheme(appearance: TopicAppearance(color: color), name: "", appTheme: ThemeCatalog.all[0]))
        }
        for theme in themes {
            for scheme in [ColorScheme.light, .dark] {
                let label = try #require(Self.hex(RunActivityTheme.primaryLabel(theme), scheme))
                for pressed in [false, true] where !(pressed && theme.isTinted) {
                    let fill = try #require(Self.hex(RunActivityTheme.primaryTint(theme, pressed: pressed), scheme))
                    let ratio = Self.contrast(label, fill)
                    #expect(ratio >= 4.5, "\(theme.appTheme.id) tinted=\(theme.isTinted) \(scheme) pressed=\(pressed): \(label) on \(fill) is \(ratio)")
                }
            }
        }
    }

    /// WCAG 2.x contrast of two `#rrggbb` colours.
    static func contrast(_ a: String, _ b: String) -> Double {
        func luminance(_ hex: String) -> Double {
            let v = Int(hex.dropFirst(), radix: 16)!
            func channel(_ shift: Int) -> Double {
                let c = Double((v >> shift) & 0xff) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let (r, g, b) = (channel(16), channel(8), channel(0))
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test func theSharedTokensResolveAndDifferFromATheme() {
        for token in QuickrPalette.sharedTokenNames {
            for scheme in [ColorScheme.light, .dark] {
                #expect(Self.hex(QuickrPalette().token(token), scheme) != nil, "\(token) \(scheme)")
            }
        }
        // A colour set that doesn't exist resolves to clear, not to a token: a sanity check that the
        // comparisons above aren't vacuous.
        #expect(Self.hex(Color("no-such-set", bundle: .main), .light) != Self.hex(QuickrPalette().ok, .light))
    }
}

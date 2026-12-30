import Foundation
import Testing

/// The rendered app icons in `ios/Resources` against `shared/icons.json` (themes.md §4.3). Pixels
/// aren't compared (they depend on the local rasteriser); the structure is: one icon set per icon
/// (`AppIcon` for the default) with three 1024 px PNGs, light and dark opaque, a preview per icon,
/// the generated Swift list, and nothing stray.
@Suite(.timeLimit(.minutes(2))) struct AppIconCatalogTests {
    static let resources = TokenDriftTests.repo.appending(path: "ios/Resources")
    static let catalog = resources.appending(path: "Assets.xcassets")
    static let previews = resources.appending(path: "IconPreviews.xcassets")

    struct Source: Decodable {
        struct Icon: Decodable { let id: String }
        let `default`: String
        let icons: [Icon]
    }

    static let source: Source = {
        let url = TokenDriftTests.repo.appending(path: "shared/icons.json")
        do {
            return try JSONDecoder().decode(Source.self, from: Data(contentsOf: url))
        } catch {
            fatalError("icons.json: \(error)")
        }
    }()

    static func setName(_ id: String) -> String { id == source.default ? "AppIcon" : "AppIcon-\(id)" }

    /// Width, height and colour type from a PNG's IHDR chunk.
    static func header(_ url: URL) throws -> (width: UInt32, height: UInt32, colorType: UInt8) {
        let data = try Data(contentsOf: url)
        try #require(data.count > 26 && data[12..<16] == Data("IHDR".utf8), "\(url.lastPathComponent) is not a PNG")
        func u32(_ at: Int) -> UInt32 { data[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        return (u32(16), u32(20), data[25])
    }

    /// `QuickrMark` (QuickrUI/Icons/QIcon.swift) is a hand-drawn copy of the default icon's glyph,
    /// `shared/icons/tally.svg`; nothing generates it.
    @Test func theDefaultIconIsTheOneQuickrMarkDraws() {
        #expect(
            Self.source.default == "tally",
            "icons.json's default is now \(Self.source.default): redraw QuickrMark (QIcon.swift) from its SVG, then update this test")
    }

    @Test func oneIconSetPerIconAndNothingStray() throws {
        let sets = try FileManager.default.contentsOfDirectory(atPath: Self.catalog.path())
            .filter { $0.hasSuffix(".appiconset") }
        #expect(Set(sets) == Set(Self.source.icons.map { "\(Self.setName($0.id)).appiconset" }))
        let previews = try FileManager.default.contentsOfDirectory(atPath: Self.previews.path())
            .filter { $0.hasSuffix(".imageset") }
        #expect(Set(previews) == Set(Self.source.icons.map { "icon-preview-\($0.id).imageset" }))
    }

    /// An asset catalogue set's `Contents.json` images.
    struct Contents: Decodable {
        struct Image: Decodable {
            struct Appearance: Decodable { let appearance: String, value: String }
            let filename: String
            let idiom: String
            let platform: String?
            let size: String?
            let scale: String?
            let appearances: [Appearance]?

            /// nil for the any-appearance image, else the luminosity value (dark, tinted).
            var luminosity: String? { appearances?.first { $0.appearance == "luminosity" }?.value }
        }
        let images: [Image]
    }

    static func contents(_ folder: URL) throws -> [String?: Contents.Image] {
        let data = try Data(contentsOf: folder.appending(path: "Contents.json"))
        let images = try JSONDecoder().decode(Contents.self, from: data).images
        #expect(
            Set(images.map(\.luminosity)).count == images.count,
            "\(folder.lastPathComponent): two images per appearance")
        return Dictionary(images.map { ($0.luminosity, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test(arguments: source.icons.map(\.id)) func iconSetHasThreeAppearances(id: String) throws {
        let name = Self.setName(id)
        let folder = Self.catalog.appending(path: "\(name).appiconset")
        let images = try Self.contents(folder)
        #expect(Set(images.keys) == [nil, "dark", "tinted"])
        // Colour type 2: truecolour without alpha (icons must be opaque); 4: grayscale with alpha
        // (the tinted variant is a glyph on transparent).
        for (luminosity, suffix, colorType) in [(nil, "", UInt8(2)), ("dark", "-dark", 2), ("tinted", "-tinted", 4)] {
            let file = "\(name)-1024\(suffix).png"
            let image = try #require(images[luminosity], "\(name): no \(luminosity ?? "any") image")
            #expect(image.filename == file)
            #expect(image.idiom == "universal" && image.platform == "ios" && image.size == "1024x1024", "\(file)")
            let png = try Self.header(folder.appending(path: file))
            #expect(png.width == 1024 && png.height == 1024, "\(file) is \(png.width)×\(png.height)")
            #expect(png.colorType == colorType, "\(file) has colour type \(png.colorType)")
        }
    }

    @Test(arguments: source.icons.map(\.id)) func previewHasLightAndDark(id: String) throws {
        let folder = Self.previews.appending(path: "icon-preview-\(id).imageset")
        let images = try Self.contents(folder)
        #expect(Set(images.keys) == [nil, "dark"])
        for (luminosity, file) in [(nil, "icon-preview-\(id).png"), ("dark", "icon-preview-\(id)-dark.png")] {
            let image = try #require(images[luminosity], "\(id): no \(luminosity ?? "any") preview")
            #expect(image.filename == file && image.idiom == "universal" && image.scale == "3x", "\(file)")
            // 72 pt at 3x, the picker's size (themes.md §6.1), opaque.
            let png = try Self.header(folder.appending(path: file))
            #expect(png.width == 216 && png.height == 216 && png.colorType == 2, "\(file)")
        }
    }

    @Test func generatedSwiftListsEveryIconInOrder() throws {
        let swift = try String(
            contentsOf: TokenDriftTests.repo.appending(path: "ios/App/Settings/App/AppIcons.generated.swift"),
            encoding: .utf8)
        let ids = swift.matches(of: /AppIconInfo\(id: "([a-z0-9-]+)"/).map { String($0.1) }
        #expect(ids == Self.source.icons.map(\.id))
        for icon in Self.source.icons where icon.id != Self.source.default {
            #expect(swift.contains("alternateName: \"AppIcon-\(icon.id)\""), "\(icon.id)")
        }
        #expect(swift.contains("id: \"\(Self.source.default)\"") && swift.contains("alternateName: nil"))
    }
}

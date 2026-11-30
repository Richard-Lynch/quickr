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

    @Test func oneIconSetPerIconAndNothingStray() throws {
        let sets = try FileManager.default.contentsOfDirectory(atPath: Self.catalog.path())
            .filter { $0.hasSuffix(".appiconset") }
        #expect(Set(sets) == Set(Self.source.icons.map { "\(Self.setName($0.id)).appiconset" }))
        let previews = try FileManager.default.contentsOfDirectory(atPath: Self.previews.path())
            .filter { $0.hasSuffix(".imageset") }
        #expect(Set(previews) == Set(Self.source.icons.map { "icon-preview-\($0.id).imageset" }))
    }

    @Test(arguments: source.icons.map(\.id)) func iconSetHasThreeAppearances(id: String) throws {
        let name = Self.setName(id)
        let folder = Self.catalog.appending(path: "\(name).appiconset")
        let contents = try String(contentsOf: folder.appending(path: "Contents.json"), encoding: .utf8)
        for (suffix, opaque) in [("", true), ("-dark", true), ("-tinted", false)] {
            let file = "\(name)-1024\(suffix).png"
            #expect(contents.contains("\"\(file)\""), "\(file) not in Contents.json")
            let png = try Self.header(folder.appending(path: file))
            #expect(png.width == 1024 && png.height == 1024, "\(file) is \(png.width)×\(png.height)")
            if opaque {
                // 2: truecolour without alpha (App Store icons must be opaque).
                #expect(png.colorType == 2, "\(file) has colour type \(png.colorType)")
            } else {
                // 0 or 4: grayscale, with or without alpha (the tinted variant).
                #expect([0, 4].contains(png.colorType), "\(file) has colour type \(png.colorType)")
            }
        }
        #expect(contents.contains("\"tinted\"") && contents.contains("\"dark\""))
    }

    @Test(arguments: source.icons.map(\.id)) func previewHasLightAndDark(id: String) throws {
        let folder = Self.previews.appending(path: "icon-preview-\(id).imageset")
        for file in ["icon-preview-\(id).png", "icon-preview-\(id)-dark.png"] {
            let png = try Self.header(folder.appending(path: file))
            #expect(png.width == 216 && png.height == 216, "\(file)")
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

import Foundation
import Testing

@testable import QuickrUI

/// The generated `ThemeColors.xcassets` and `ThemeCatalog` against `shared/fixtures/theme-vectors.json`
/// (themes.md §2.3, §2.5): every theme, token and mode, and nothing else in the catalogue.
@Suite(.timeLimit(.minutes(2))) struct ThemeCatalogTests {
    static let catalog = TokenDriftTests.repo.appending(
        path: "ios/QuickrKit/Sources/QuickrUI/Resources/ThemeColors.xcassets")

    struct Vectors: Decodable {
        struct Meta: Decodable {
            let `default`: String
            let retired: [String: String]
            let tokens: [String]
        }

        struct Theme: Decodable {
            let id: String
            let name: String
            let blurb: String
            let light: [String: String]
            let dark: [String: String]
        }

        let meta: Meta
        let themes: [Theme]
    }

    static let vectors: Vectors = {
        let url = TokenDriftTests.repo.appending(path: "shared/fixtures/theme-vectors.json")
        do {
            return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        } catch {
            fatalError("theme-vectors.json: \(error)")
        }
    }()

    static func entries(of url: URL, suffix: String? = nil) throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path())
        return Set(names.filter { name in suffix.map { name.hasSuffix($0) } ?? (name != "Contents.json") })
    }

    @Test func catalogueHasOneNamespaceFolderPerTheme() throws {
        #expect(try Self.entries(of: Self.catalog) == Set(Self.vectors.themes.map(\.id)))
        for theme in Self.vectors.themes {
            let folder = Self.catalog.appending(path: theme.id)
            struct Namespace: Decodable {
                struct Properties: Decodable {
                    let providesNamespace: Bool
                    enum CodingKeys: String, CodingKey { case providesNamespace = "provides-namespace" }
                }
                let properties: Properties
            }
            let data = try Data(contentsOf: folder.appending(path: "Contents.json"))
            #expect(try JSONDecoder().decode(Namespace.self, from: data).properties.providesNamespace, "\(theme.id)")
            #expect(try Self.entries(of: folder) == Set(Self.vectors.meta.tokens.map { "\($0).colorset" }))
        }
    }

    @Test(arguments: vectors.themes.map(\.id)) func colourSetsMatchTheVectors(id: String) throws {
        let theme = try #require(Self.vectors.themes.first { $0.id == id })
        let folder = Self.catalog.appending(path: id)
        for token in Self.vectors.meta.tokens {
            let (any, dark) = try TokenDriftTests.colorSet(token, in: folder)
            #expect(any == theme.light[token], "\(id)/\(token) light")
            #expect(dark == theme.dark[token], "\(id)/\(token) dark")
        }
    }

    @Test func themeCatalogMatchesTheVectors() {
        #expect(ThemeCatalog.all.map(\.id) == Self.vectors.themes.map(\.id))
        #expect(ThemeCatalog.all.map(\.name) == Self.vectors.themes.map(\.name))
        #expect(ThemeCatalog.all.map(\.blurb) == Self.vectors.themes.map(\.blurb))
        #expect(ThemeCatalog.defaultID == Self.vectors.meta.default)
        #expect(ThemeCatalog.retired == Self.vectors.meta.retired)
        #expect(ThemeCatalog.tokenNames == Self.vectors.meta.tokens)
    }
}

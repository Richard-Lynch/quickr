import XCTest

/// TI's gate (themes.md §7.3): a theme change repaints in place. On `-QuickrThemeSpike`, it bumps the
/// counter, pushes a level, cycles the theme, and asserts that the counter and the level survived and
/// that the accent tile (and `TopicTheme.default`'s tint) now sample as the new theme's accent from
/// `shared/fixtures/theme-vectors.json`, ±3 per channel. Light and dark.
final class ThemeSpikeUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }
    override func tearDown() { XCUIDevice.shared.appearance = .light }

    @MainActor func testThemeChangeRepaintsInPlaceLight() throws { try run(.light, mode: "light") }
    @MainActor func testThemeChangeRepaintsInPlaceDark() throws { try run(.dark, mode: "dark") }

    @MainActor
    private func run(_ appearance: XCUIDevice.Appearance, mode: String) throws {
        XCUIDevice.shared.appearance = appearance
        let vectors = try ThemeVectors.load()
        let app = XCUIApplication()
        app.launchArguments = ["-QuickrThemeSpike", "-QuickrTheme", vectors.defaultID]
        app.launch()

        let theme = app.staticTexts["spike.theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10))
        XCTAssertEqual(theme.label, vectors.defaultID, "starts on the launch argument's theme")
        try assertAccent(app, vectors.accent(of: theme.label, mode: mode), "before")

        app.buttons["spike.count"].tap()
        app.buttons["spike.count"].tap()
        app.buttons["spike.push"].tap()
        XCTAssertTrue(app.staticTexts["Level 1"].waitForExistence(timeout: 5))

        app.buttons["spike.next"].tap()
        // The spike cycles in catalogue order.
        XCTAssertGreaterThan(vectors.ids.count, 1, "the catalogue has a second theme")
        let start = try XCTUnwrap(vectors.ids.firstIndex(of: vectors.defaultID))
        let next = vectors.ids[(start + 1) % vectors.ids.count]
        XCTAssertTrue(
            app.staticTexts.matching(identifier: "spike.theme").element.label == next, "the theme changed to \(next)")
        XCTAssertTrue(app.staticTexts["Level 1"].exists, "the pushed level survived")
        XCTAssertEqual(app.buttons["spike.count"].label, "Count 2", "the counter survived")
        try assertAccent(app, vectors.accent(of: next, mode: mode), "after")
    }

    @MainActor
    private func assertAccent(_ app: XCUIApplication, _ expected: RGB, _ when: String) throws {
        let shot = app.screenshot()
        attach(shot, when)
        for id in ["spike.accent", "spike.topicDefault"] {
            let tile = app.descendants(matching: .any)[id]
            XCTAssertTrue(tile.exists, "\(id) exists")
            let got = try XCTUnwrap(RGB.sample(shot, at: CGPoint(x: tile.frame.midX, y: tile.frame.midY)))
            XCTAssertTrue(got.near(expected, by: 3), "\(when): \(id) is \(got), expected \(expected)")
        }
    }

    private func attach(_ shot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "theme-spike-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// `shared/fixtures/theme-vectors.json`, read from the source tree (the simulator shares the host's
/// file system).
private struct ThemeVectors {
    let defaultID: String
    let ids: [String]
    private let accents: [String: [String: String]]  // id → mode → "#rrggbb"

    static func load(file: String = #filePath) throws -> ThemeVectors {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent()  // ios/UITests
            .appending(path: "../../shared/fixtures/theme-vectors.json").standardized
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let meta = try XCTUnwrap(json["meta"] as? [String: Any])
        let themes = try XCTUnwrap(json["themes"] as? [[String: Any]])
        var accents: [String: [String: String]] = [:]
        for theme in themes {
            let id = try XCTUnwrap(theme["id"] as? String)
            for mode in ["light", "dark"] {
                let tokens = try XCTUnwrap(theme[mode] as? [String: String])
                accents[id, default: [:]][mode] = try XCTUnwrap(tokens["accent"])
            }
        }
        return ThemeVectors(
            defaultID: try XCTUnwrap(meta["default"] as? String), ids: themes.compactMap { $0["id"] as? String },
            accents: accents)
    }

    func accent(of id: String, mode: String) throws -> RGB {
        try XCTUnwrap(RGB(hex: try XCTUnwrap(accents[id]?[mode], "no theme \(id)")))
    }
}

private struct RGB: CustomStringConvertible {
    var red: Int, green: Int, blue: Int
    var description: String { String(format: "#%02x%02x%02x", red, green, blue) }

    init(red: Int, green: Int, blue: Int) { (self.red, self.green, self.blue) = (red, green, blue) }

    init?(hex: String) {
        guard hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: value >> 16 & 0xff, green: value >> 8 & 0xff, blue: value & 0xff)
    }

    func near(_ other: RGB, by tolerance: Int) -> Bool {
        abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance && abs(blue - other.blue) <= tolerance
    }

    /// The screenshot's sRGB colour at `point` (in points), as `BuilderUITests+T2M3`'s `pixel(in:at:)`.
    static func sample(_ shot: XCUIScreenshot, at point: CGPoint) -> RGB? {
        let image = shot.image
        guard let cgImage = image.cgImage else { return nil }
        let x = Int(point.x * image.scale), y = Int(point.y * image.scale)
        var rgba = [UInt8](repeating: 0, count: 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: -x, y: y - cgImage.height + 1, width: cgImage.width, height: cgImage.height))
            return true
        }
        return drawn ? RGB(red: Int(rgba[0]), green: Int(rgba[1]), blue: Int(rgba[2])) : nil
    }
}

import XCTest

/// TI's gate (themes.md §7.3): a theme change repaints in place. On `-QuickrThemeSpike`, it bumps the
/// counter, pushes a level, cycles the theme, and asserts that the counter and the level survived and
/// that the accent tile (and `TopicTheme.default`'s tint) now sample as the new theme's accent from
/// `shared/fixtures/theme-vectors.json`, ±3 per channel. Light and dark.
final class ThemeSpikeUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }
    // Light again once the class is done. Not after each test: flipping the appearance while the
    // previous app instance was still up made the next launch drop a tap (the light run after the
    // dark one failed with "Count 1"; alone it passed).
    /// The appearance before this class ran, put back after it (each test sets its own).
    nonisolated(unsafe) private static var previousAppearance: XCUIDevice.Appearance = .unspecified
    override class func setUp() { previousAppearance = XCUIDevice.shared.appearance }
    override class func tearDown() { XCUIDevice.shared.appearance = previousAppearance }

    @MainActor func testThemeChangeRepaintsInPlaceLight() throws { try run(.light, mode: "light") }
    @MainActor func testThemeChangeRepaintsInPlaceDark() throws { try run(.dark, mode: "dark") }

    /// The widget and Live Activity views (in the app's gallery) draw the launch theme's paper.
    @MainActor func testWidgetGalleryDrawsTheThemeLight() throws { try gallery(.light, mode: "light") }
    @MainActor func testWidgetGalleryDrawsTheThemeDark() throws { try gallery(.dark, mode: "dark") }

    @MainActor
    private func gallery(_ appearance: XCUIDevice.Appearance, mode: String) throws {
        XCUIDevice.shared.appearance = appearance
        let vectors = try ThemeVectors.load()
        let theme = try XCTUnwrap(vectors.ids.first { $0 != vectors.defaultID })
        let paper = try vectors.token("paper", of: theme, mode: mode)
        for (page, id) in [("home", "widget.small.headache"), ("la", "activity.step")] {
            let app = XCUIApplication()
            app.launchArguments = ["-QuickrWidgetGallery", page, "-QuickrTheme", theme]
            app.launch()
            let view = app.descendants(matching: .any)[id]
            XCTAssertTrue(view.waitForExistence(timeout: 15), "\(id) shows")
            let shot = app.screenshot()
            attach(shot, "gallery-\(page)-\(theme)-\(mode)")
            // The padding inside the right edge, halfway down: the background, not the content.
            let got = try XCTUnwrap(RGB.sample(shot, at: CGPoint(x: view.frame.maxX - 5, y: view.frame.midY)))
            XCTAssertTrue(got.near(paper, by: 3), "\(id) background is \(got), expected \(theme)'s paper \(paper)")
            app.terminate()
        }
    }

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

        // Each tap lands before the next (a quick second tap can be dropped right after launch).
        let count = app.buttons["spike.count"]
        count.tap()
        XCTAssertTrue(app.buttons["Count 1"].waitForExistence(timeout: 5), "the counter counts")
        count.tap()
        XCTAssertTrue(app.buttons["Count 2"].waitForExistence(timeout: 5), "the counter counts")
        app.buttons["spike.push"].tap()
        XCTAssertTrue(app.staticTexts["Level 1"].waitForExistence(timeout: 5))

        let primaryRuns = app.buttons["spike.primary"].value as? String
        XCTAssertTrue(primaryRuns?.hasPrefix("body runs ") == true, "spike.primary counts its body's runs")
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
        // The primary repainted (above) without its view's body running again: the environment
        // default's read in the button style is what's tracked, not the parent's re-render.
        XCTAssertEqual(
            app.buttons["spike.primary"].value as? String, primaryRuns, "spike.primary's body didn't run again")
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
        // The primary button's capsule, just inside its left end (clear of the label).
        let primary = app.buttons["spike.primary"]
        XCTAssertTrue(primary.exists, "spike.primary exists")
        let fill = try XCTUnwrap(RGB.sample(shot, at: CGPoint(x: primary.frame.minX + 4, y: primary.frame.midY)))
        XCTAssertTrue(fill.near(expected, by: 3), "\(when): spike.primary is \(fill), expected \(expected)")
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
    private let tokens: [String: [String: [String: String]]]  // id → mode → token → "#rrggbb"

    static func load(file: String = #filePath) throws -> ThemeVectors {
        let url = URL(fileURLWithPath: file).deletingLastPathComponent()  // ios/UITests
            .appending(path: "../../shared/fixtures/theme-vectors.json").standardized
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let meta = try XCTUnwrap(json["meta"] as? [String: Any])
        let themes = try XCTUnwrap(json["themes"] as? [[String: Any]])
        var tokens: [String: [String: [String: String]]] = [:]
        for theme in themes {
            let id = try XCTUnwrap(theme["id"] as? String)
            for mode in ["light", "dark"] {
                tokens[id, default: [:]][mode] = try XCTUnwrap(theme[mode] as? [String: String])
            }
        }
        return ThemeVectors(
            defaultID: try XCTUnwrap(meta["default"] as? String), ids: themes.compactMap { $0["id"] as? String },
            tokens: tokens)
    }

    func accent(of id: String, mode: String) throws -> RGB { try token("accent", of: id, mode: mode) }

    func token(_ token: String, of id: String, mode: String) throws -> RGB {
        try XCTUnwrap(RGB(hex: try XCTUnwrap(tokens[id]?[mode]?[token], "no \(token) in \(id) \(mode)")))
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

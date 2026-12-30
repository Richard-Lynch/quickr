#if os(iOS)
import SwiftUI

/// The PWA's stroke icons (`frontend/src/components/ui/Icon.tsx`). Most map to an SF Symbol;
/// the rest are ported as paths on the PWA's 24-unit grid.
///
/// `QIcon.plus.view(size: 20)` draws one; `systemName` feeds `Label` and toolbar APIs.
public enum QIcon: String, CaseIterable, Sendable {
    case plus, x, check, search, chevronLeft, chevronRight, chevronDown, up, down, trash, edit
    case archive, restore, record, list, chart, layers, download, settings, home, dots, eye
    case alert, info, clock, grip, cloudOff, sync, bell, share, plusSquare, phone
    // The run controls (timers.md §11).
    case play, pause, stop, skip, flag, timer

    /// The SF Symbol it maps to, or nil when it is drawn as a path.
    public var systemName: String? {
        switch self {
        case .plus: "plus"
        case .x: "xmark"
        case .check: "checkmark"
        case .search: "magnifyingglass"
        case .chevronLeft: "chevron.left"
        case .chevronRight: "chevron.right"
        case .chevronDown, .down: "chevron.down"
        case .up: "chevron.up"
        case .trash: "trash"
        case .edit: "pencil"
        case .archive: "archivebox"
        case .restore: "arrow.counterclockwise"
        case .record: "record.circle"
        case .list: "list.bullet"
        case .chart: "chart.bar.xaxis"
        case .layers: "square.3.layers.3d"
        case .download: "arrow.down.to.line"
        case .settings: "gearshape"
        case .home: "house"
        case .dots: "ellipsis"
        case .eye: "eye"
        case .alert: "exclamationmark.triangle"
        case .info: "info.circle"
        case .clock: "clock"
        case .cloudOff: "icloud.slash"
        case .sync: "arrow.triangle.2.circlepath"
        case .bell: "bell"
        case .share: "square.and.arrow.up"
        case .plusSquare: "plus.square"
        case .phone: "iphone"
        case .play: "play"
        case .pause: "pause"
        case .stop: "stop"
        case .skip: "forward.end"
        case .flag: "flag"
        case .timer: "timer"
        case .grip: nil
        }
    }

    /// The icon at `size` points, in the current foreground style. `weight` thickens the stroke
    /// (the PWA uses 2 by default and up to 3 for small glyphs on filled circles).
    @MainActor
    public func view(size: CGFloat = 20, weight: Font.Weight = .semibold) -> some View {
        QIconView(self, size: size, weight: weight)
    }
}

/// Draws a ``QIcon``. Decorative by default: label the control that contains it.
public struct QIconView: View {
    let icon: QIcon
    let size: CGFloat
    let weight: Font.Weight

    public init(_ icon: QIcon, size: CGFloat = 20, weight: Font.Weight = .semibold) {
        self.icon = icon
        self.size = size
        self.weight = weight
    }

    public var body: some View {
        Group {
            if let name = icon.systemName {
                // SF Symbols draw at about 0.8 of the point size; the PWA's glyphs fill ~0.75 of
                // their 24-unit box, so a font of 0.8 × size lines the two up.
                Image(systemName: name)
                    .font(.system(size: size * 0.8, weight: weight))
            } else {
                GripShape()
                    .fill(.foreground)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The PWA's drag handle: two columns of three dots (24-unit grid, 3.2 stroke round caps).
struct GripShape: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let radius = 1.6 * unit
        var path = Path()
        for x in [9.0, 15.0] {
            for y in [6.0, 12.0, 18.0] {
                let c = CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit)
                path.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            }
        }
        return path
    }
}

/// The trackR mark: the default app icon's glyph, Tally (`shared/icons/tally.svg`): four strokes and
/// a slash, in on-accent on an accent rounded square. Redraw it by hand if `shared/icons.json`'s
/// default changes.
public struct QuickrMark: View {
    let size: CGFloat

    public init(size: CGFloat = 28) {
        self.size = size
    }

    public var body: some View {
        // The SVG's 512 box, scaled to `size`.
        let s = size / 512
        let ink = Color.qr.onAccent
        Canvas { ctx, _ in
            var strokes = Path()
            for x in [164.0, 228, 292, 356] {
                strokes.move(to: CGPoint(x: x * s, y: 150 * s))
                strokes.addLine(to: CGPoint(x: x * s, y: 362 * s))
            }
            ctx.stroke(strokes, with: .color(ink), style: StrokeStyle(lineWidth: 40 * s, lineCap: .round))
            var slash = Path()
            slash.move(to: CGPoint(x: 124 * s, y: 322 * s))
            slash.addLine(to: CGPoint(x: 396 * s, y: 194 * s))
            ctx.stroke(slash, with: .color(ink), style: StrokeStyle(lineWidth: 44 * s, lineCap: .round))
        }
        .frame(width: size, height: size)
        .background(Color.qr.accent, in: RoundedRectangle(cornerRadius: size * 116 / 512, style: .continuous))
        .accessibilityHidden(true)
    }
}

#Preview("Icons") {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 16) {
        ForEach(QIcon.allCases, id: \.self) { icon in
            VStack(spacing: 4) {
                icon.view(size: 24)
                Text(icon.rawValue).font(.qr(.monoCaption)).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
    }
    .foregroundStyle(.qr.ink)
    .padding()
    .background(Color.qr.paper)
}
#endif

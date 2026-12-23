import CoreGraphics
import ParallaxCore

/// Where a chat message came from, drawn as that platform's logo on a small
/// rounded tile so every row lines up.
public enum PlatformLogo: Hashable, Sendable {
    case youtube, x, twitch
    /// No logo of its own: a dot in this color.
    case other(RGBAColor)

    func draw(in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        // The tile, with the logo's paths in the usual 24×24, y-down box.
        let tile = CGPath(roundedRect: rect, cornerWidth: rect.width * 0.26, cornerHeight: rect.height * 0.26, transform: nil)
        context.addPath(tile)
        context.setFillColor(background)
        context.fillPath()
        func place(_ path: CGPath, scale: CGFloat) -> CGPath {
            let s = rect.width / 24 * scale
            var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: s, y: -s).translatedBy(x: -12, y: -12)
            return path.copy(using: &t)!
        }
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        switch self {
        case .youtube:
            // The play triangle; the red tile is the rest of the logo.
            context.setFillColor(white)
            context.addPath(place(Self.polygons(Self.playOutline), scale: 1))
            context.fillPath()
        case .x:
            context.setFillColor(white)
            context.addPath(place(Self.polygons(Self.xOutline), scale: 0.68))
            context.fillPath(using: .evenOdd)
            // A hairline, so the black tile doesn't sink into a dark box.
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: rect.width * 0.26,
                                   cornerHeight: rect.height * 0.26, transform: nil))
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.3))
            context.setLineWidth(max(1, rect.width / 24))
            context.strokePath()
        case .twitch:
            context.setFillColor(white)
            context.addPath(place(Self.polygons(Self.twitchOutline), scale: 0.72))
            context.fillPath(using: .evenOdd)
        case .other:
            context.setFillColor(white)
            context.fillEllipse(in: rect.insetBy(dx: rect.width * 0.32, dy: rect.height * 0.32))
        }
    }

    private var background: CGColor {
        switch self {
        case .youtube: CGColor(srgbRed: 1, green: 0, blue: 0.13, alpha: 1)
        case .x: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        case .twitch: CGColor(srgbRed: 0.57, green: 0.27, blue: 1, alpha: 1)
        case .other(let c): CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
        }
    }

    private static func polygons(_ polygons: [[(CGFloat, CGFloat)]]) -> CGPath {
        let path = CGMutablePath()
        for points in polygons {
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
        return path
    }

    private static let playOutline: [[(CGFloat, CGFloat)]] = ([[(9, 6.6), (18, 12), (9, 17.4)]])

    private static let xOutline: [[(CGFloat, CGFloat)]] = ([
        [(18.244, 2.25), (21.552, 2.25), (14.325, 10.51), (22.827, 21.75), (16.17, 21.75), (10.956, 14.933), (4.99, 21.75),
         (1.68, 21.75), (9.41, 12.915), (1.254, 2.25), (8.08, 2.25), (12.793, 8.481)],
        [(17.083, 19.77), (18.916, 19.77), (7.084, 4.126), (5.117, 4.126)],
    ])

    private static let twitchOutline: [[(CGFloat, CGFloat)]] = ([
        [(6, 0), (1.714, 4.286), (1.714, 19.714), (6.857, 19.714), (6.857, 24), (11.143, 19.714), (14.571, 19.714), (22.286, 12), (22.286, 0)],
        [(20.571, 11.143), (17.143, 14.571), (13.714, 14.571), (10.714, 17.571), (10.714, 14.571), (6.857, 14.571), (6.857, 1.714), (20.571, 1.714)],
        [(11.571, 4.714), (13.286, 4.714), (13.286, 9.857), (11.571, 9.857)],
        [(16.286, 4.714), (18, 4.714), (18, 9.857), (16.286, 9.857)],
    ])
}

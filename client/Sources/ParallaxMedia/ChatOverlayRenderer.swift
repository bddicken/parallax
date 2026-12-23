import AppKit
import CoreImage
import ParallaxCore

public struct ChatOverlayLine: Hashable, Sendable {
    /// The chat message's ID, to tell which messages are new.
    public var id: String
    public var author: String
    public var text: String
    public var logo: PlatformLogo

    public init(id: String = UUID().uuidString, author: String, text: String, logo: PlatformLogo) {
        self.id = id
        self.author = author
        self.text = text
        self.logo = logo
    }
}

/// The chat feed as layers, so it can slide up as messages come in and fade
/// out at the top (see `ChatFeedNode`).
struct ChatFeedLayers: @unchecked Sendable {
    /// The shared box, the size of the feed's frame.
    var background: CIImage
    /// Every message where it rests, and more above the box: what's about to
    /// slide out, plus `headroom` for a slide that starts during another.
    var messages: CIImage
    /// Opaque where messages show, fading out toward the top of the box.
    var mask: CIImage
    /// How far the new messages push the others up.
    var shift: CGFloat
    /// How much farther than `shift` below its resting place the feed can
    /// start without running out of messages at the top.
    var headroom: CGFloat
    var size: CGSize

    /// The feed with its messages `offset` below where they rest.
    func frame(offset: CGFloat) -> CIImage {
        messages
            .transformed(by: CGAffineTransform(translationX: 0, y: -offset))
            .cropped(to: CGRect(origin: .zero, size: size))
            .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            .composited(over: background)
    }
}

/// Draws chat into images the compositor places like any other source.
@MainActor
enum ChatOverlayRenderer {
    static let feedSize = CGSize(width: 500, height: 990)
    static let bannerSize = CGSize(width: 1600, height: 240)

    /// The feed at rest.
    static func feed(_ lines: [ChatOverlayLine], size: CGSize = feedSize, scale: CGFloat = 1) -> CIImage {
        feedLayers(lines, arriving: 0, size: size, scale: scale).frame(offset: 0)
    }

    /// The feed: newest message at the bottom, older ones stacked above until
    /// they fade out at the top, all in one shared semi-transparent box that
    /// fills the feed's frame. The newest `arriving` messages are ready to
    /// slide in. Drawn at the pixel size of its box on the canvas so text
    /// keeps its size and reflows as the box is resized; `scale` is canvas
    /// height / 1080 times the text size.
    static func feedLayers(_ lines: [ChatOverlayLine], arriving: Int, size: CGSize = feedSize,
                           scale: CGFloat = 1) -> ChatFeedLayers {
        let pad = 12 * scale, gap = 6 * scale, radius = 14 * scale
        let icon = 20 * scale, textX = pad + icon + 8 * scale
        let lineHeight = 25 * scale
        let width = max(1, size.width - textX - pad)
        let headroom = 160 * scale

        var placed: [(line: ChatOverlayLine, text: NSAttributedString, rect: CGRect)] = []
        var y = pad, shift: CGFloat = 0
        for (i, line) in lines.enumerated().reversed() {
            guard y < size.height + shift + headroom else { break }
            let text = row(line, scale: scale, lineHeight: lineHeight)
            let height = ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
            placed.append((line, text, CGRect(x: textX, y: y, width: width, height: height)))
            y += height + gap
            // More than a boxful at once just slides in a fresh boxful.
            if i >= lines.count - arriving { shift = min(y - pad, size.height) }
        }
        let messages = draw(size: CGSize(width: size.width, height: size.height + shift + headroom)) { context, _ in
            for p in placed {
                p.text.draw(with: p.rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                p.line.logo.draw(in: CGRect(x: pad, y: p.rect.maxY - (lineHeight + icon) / 2 - scale, width: icon, height: icon),
                                 context: context)
            }
        }
        let background = draw(size: size) { _, size in
            let rect = CGRect(origin: .zero, size: size)
            NSColor(white: 0, alpha: 0.6).setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        // Tall enough that a message is seen leaving, but never most of a short box.
        let fade = min(110 * scale, size.height * 0.35)
        let mask = draw(size: size) { context, size in
            let stops: [(CGFloat, CGFloat)] = [(0, 0), (pad / size.height, 1), (1 - fade / size.height, 1),
                                               (1 - fade / size.height * 0.45, 0.45), (1 - 4 * scale / size.height, 0), (1, 0)]
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      colors: stops.map { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: $0.1) } as CFArray,
                                      locations: stops.map(\.0))!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        return ChatFeedLayers(background: background, messages: messages, mask: mask, shift: shift, headroom: headroom, size: size)
    }

    /// The message the host picked, on a card that fills `size` whatever its
    /// shape, in the biggest text that fits. `scale` is canvas height / 1080.
    static func banner(_ line: ChatOverlayLine, size: CGSize = bannerSize, scale: CGFloat = 1) -> CIImage {
        let short = min(size.width, size.height)
        let pad = min(max(short * 0.11, 10 * scale), 44 * scale)
        let icon = min(max(size.height * 0.17, 22 * scale), 60 * scale, size.width * 0.14)
        let nameSpace = icon * 0.35, nameGap = icon * 0.22
        let room = CGSize(width: max(1, size.width - pad * 2), height: max(1, size.height - pad * 2 - icon - nameGap))
        func name(_ fontSize: CGFloat) -> NSAttributedString {
            NSAttributedString(string: line.author, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: nameColor(line.author),
                .paragraphStyle: truncating,
            ])
        }
        // Long names shrink to fit, down to half size.
        let shrink = (room.width - icon - nameSpace) / (name(icon * 0.8).size().width + 2)
        let author = name(icon * 0.8 * min(1, max(0.5, shrink)))
        let nameSize = author.size()
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

        let message = line.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        func text(_ fontSize: CGFloat) -> NSAttributedString {
            NSAttributedString(string: message, attributes: [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: NSColor.white,
            ])
        }
        func measure(_ text: NSAttributedString) -> CGSize {
            text.boundingRect(with: CGSize(width: room.width, height: .greatestFiniteMagnitude), options: options).size
        }
        let longestWord = message.components(separatedBy: " ").max { $0.count < $1.count } ?? ""
        func fits(_ fontSize: CGFloat) -> Bool {
            // A word wider than the card would be split across lines.
            let word = NSAttributedString(string: longestWord, attributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)])
            return word.size().width <= room.width && measure(text(fontSize)).height <= room.height
        }
        // Below the smallest readable size, the end is cut off instead.
        var low = 16 * scale, high = max(low, min(size.height * 0.5, 160 * scale))
        for _ in 0..<9 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        let fitted = text(low), measured = measure(fitted)
        let textSize = CGSize(width: min(room.width, ceil(measured.width)), height: min(room.height, ceil(measured.height)))
        // Name and message share a left edge, centered on the card together.
        let width = min(room.width, max(textSize.width, icon + nameSpace + ceil(nameSize.width)))
        let left = (size.width - width) / 2
        let top = (size.height + icon + nameGap + textSize.height) / 2

        return draw(size: size) { context, size in
            let radius = min(28 * scale, short * 0.2), stroke = 2 * scale
            let card = CGRect(origin: .zero, size: size)
            NSColor(white: 0.06, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius).fill()
            NSColor(white: 1, alpha: 0.14).setStroke()
            let edge = NSBezierPath(roundedRect: card.insetBy(dx: stroke / 2, dy: stroke / 2), xRadius: radius, yRadius: radius)
            edge.lineWidth = stroke
            edge.stroke()
            line.logo.draw(in: CGRect(x: left, y: top - icon, width: icon, height: icon), context: context)
            author.draw(with: CGRect(x: left + icon + nameSpace, y: top - (icon + nameSize.height) / 2,
                                   width: max(1, width - icon - nameSpace), height: nameSize.height), options: options)
            fitted.draw(with: CGRect(x: left, y: top - icon - nameGap - textSize.height, width: width, height: textSize.height),
                        options: options.union(.truncatesLastVisibleLine))
        }
    }

    private static let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    /// Name and message on the same line, wrapping together.
    private static func row(_ line: ChatOverlayLine, scale: CGFloat, lineHeight: CGFloat) -> NSAttributedString {
        // Fixed, so emoji don't push lines apart.
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        let s = NSMutableAttributedString(string: line.author + "  ", attributes: [
            .font: NSFont.systemFont(ofSize: 19 * scale, weight: .bold),
            .foregroundColor: nameColor(line.author),
        ])
        // A message is one paragraph, however it was typed.
        let text = line.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        s.append(NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 20 * scale, weight: .medium),
            .foregroundColor: NSColor.white,
        ]))
        s.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// Each person keeps one color, so a conversation is easy to follow. The
    /// logo already says which platform they're on.
    static func nameColor(_ author: String) -> NSColor {
        // `hashValue` changes every launch; FNV-1a doesn't.
        let hash = author.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        let c = nameColors[Int((hash ^ hash >> 16) % UInt32(nameColors.count))]
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }

    /// Bright and soft enough to read on a dark box.
    private static let nameColors: [(CGFloat, CGFloat, CGFloat)] = [
        (1, 0.54, 0.5), (1, 0.7, 0.4), (0.98, 0.84, 0.42), (0.56, 0.88, 0.52),
        (0.4, 0.88, 0.78), (0.45, 0.78, 1), (0.66, 0.68, 1), (0.85, 0.62, 1), (1, 0.58, 0.82),
    ]

    private static func draw(size: CGSize, _ body: (CGContext, CGSize) -> Void) -> CIImage {
        let ctx = CGContext(data: nil, width: max(1, Int(size.width)), height: max(1, Int(size.height)), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        body(ctx, size)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage().map { CIImage(cgImage: $0) } ?? CIImage.empty()
    }
}

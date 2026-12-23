import AppKit
import CoreImage
import ParallaxCore

/// One burst of emoji from a chat message: they fly up from the bottom of
/// the screen, then each pops into a ring of little ones that fall and fade.
/// Where everything is depends only on the time since it started.
struct EmojiStorm: Sendable {
    static let count = 20
    /// Little ones each emoji pops into.
    static let shards = 6
    /// Until the last little one has faded.
    static let seconds = maxDelay + maxRise + shardSeconds

    private static let maxDelay = 0.7, maxRise = 1.5, popSeconds = 0.16, shardSeconds = 0.9

    /// One emoji to draw. Lengths are in canvas heights, from the bottom
    /// middle of the canvas.
    struct Sprite: Equatable {
        var emoji: Int
        var x: Double, y: Double
        var size: Double
        var angle: Double
        var alpha: Double
    }

    private struct Flyer {
        var emoji: Int
        var delay: Double, rise: Double
        /// Across the canvas, -0.5 to 0.5 of its width.
        var column: Double
        var drift: Double, top: Double, size: Double, tilt: Double, spin: Double
    }

    let emoji: [String]
    let start: Double
    private let flyers: [Flyer]

    /// `emoji` share the storm evenly. `seed` picks the paths.
    init(emoji: [String], start: Double, seed: UInt64 = .random(in: .min ... .max)) {
        self.emoji = emoji
        self.start = start
        var random = SeededRandom(seed)
        // One per column so they fill the width, taking off in random order.
        let order = (0..<Self.count).shuffled(using: &random)
        flyers = order.enumerated().map { i, column in
            Flyer(emoji: i % max(1, emoji.count),
                  delay: Self.maxDelay * Double(i) / Double(Self.count - 1),
                  rise: .random(in: 1.0...Self.maxRise, using: &random),
                  column: ((Double(column) + .random(in: 0.2...0.8, using: &random)) / Double(Self.count) - 0.5) * 0.92,
                  drift: .random(in: -0.09...0.09, using: &random),
                  top: .random(in: 0.42...0.86, using: &random),
                  size: .random(in: 0.065...0.115, using: &random),
                  tilt: .random(in: -0.35...0.35, using: &random),
                  spin: .random(in: 0..<(2 * .pi), using: &random))
        }
    }

    func isOver(at time: Double) -> Bool { time - start >= Self.seconds }

    /// What to draw at `time`, back to front. `aspect` is canvas width / height.
    func sprites(at time: Double, aspect: Double) -> [Sprite] {
        guard !emoji.isEmpty else { return [] }
        var sprites: [Sprite] = []
        for f in flyers {
            let t = time - start - f.delay
            guard t > 0 else { continue }
            let x0 = f.column * aspect
            if t < f.rise {
                // Fast off the bottom, slowing to a hang at the top.
                let p = t / f.rise, up = 1 - pow(1 - p, 2.6)
                sprites.append(Sprite(emoji: f.emoji, x: x0 + f.drift * p + 0.012 * sin(t * 7 + f.spin),
                                      y: -f.size + (f.top + f.size) * up, size: f.size,
                                      angle: f.tilt + 0.22 * sin(t * 5 + f.spin), alpha: 1))
                continue
            }
            let popped = t - f.rise
            let x = x0 + f.drift + 0.012 * sin(f.rise * 7 + f.spin)
            if popped < Self.popSeconds {
                let p = popped / Self.popSeconds
                sprites.append(Sprite(emoji: f.emoji, x: x, y: f.top, size: f.size * (1 + 0.8 * p),
                                      angle: f.tilt + 0.22 * sin(f.rise * 5 + f.spin), alpha: 1 - p))
            }
            guard popped < Self.shardSeconds else { continue }
            let p = popped / Self.shardSeconds
            // Thrown out hard, slowed by the air, pulled down.
            let out = f.size * 2.1 * (1 - pow(1 - p, 3))
            for k in 0..<Self.shards {
                let a = f.spin + 2 * .pi * Double(k) / Double(Self.shards)
                sprites.append(Sprite(emoji: f.emoji, x: x + cos(a) * out, y: f.top + sin(a) * out - 0.16 * p * p,
                                      size: f.size * 0.42 * (1 - 0.4 * p), angle: a + p * 3 * (k.isMultiple(of: 2) ? 1 : -1),
                                      alpha: 1 - p * p))
            }
        }
        return sprites
    }

}

/// Draws an animation's frames off the compositor's thread: while it shows
/// one, the next is drawn, timed for when that will be shown.
final class FrameAhead: @unchecked Sendable {
    private let frameSeconds: Double
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var frame: CIImage?
    private var isDrawing = false
    /// The time the latest frame was drawn for.
    private var drawnFor = -Double.infinity
    /// Goes up when it's cleared, so a frame still being drawn is dropped.
    private var generation = 0

    init(label: String, fps: Int) {
        queue = DispatchQueue(label: label, qos: .userInteractive)
        frameSeconds = 1 / Double(max(1, fps))
    }

    /// The frame to show at `time`, starting on the next with `draw`, which
    /// runs on this object's own queue, one at a time.
    func image(at time: Double, draw: @escaping @Sendable (Double) -> CIImage?) -> CIImage? {
        lock.withLock {
            let next = time + frameSeconds
            // The recording and the program ask for the same frame.
            if !isDrawing, next > drawnFor {
                isDrawing = true
                drawnFor = next
                let started = generation
                queue.async { [self] in
                    let image = draw(next)
                    lock.withLock {
                        if generation == started { frame = image }
                        isDrawing = false
                    }
                }
            }
            return frame
        }
    }

    func clear() {
        lock.withLock {
            frame = nil
            generation += 1
        }
    }
}

/// Plays emoji storms over the scene. Draws nothing, and costs nothing,
/// between them.
final class EmojiStormNode: VideoSourceNode, @unchecked Sendable {
    /// More at once would only hide the stream, so a busy chat's extra
    /// emoji are skipped until one finishes.
    static let maxStorms = 4

    /// Drawn no bigger than 1080 high: these move too fast to tell, and 4K
    /// frames take four times as long.
    private let size: CGSize
    private let ahead: FrameAhead
    private let lock = NSLock()
    private var storms: [EmojiStorm] = []
    /// Only touched while drawing.
    private var glyphs: [String: CGImage] = [:]

    init(size: CGSize, fps: Int) {
        let scale = min(1, 1080 / max(1, size.height))
        self.size = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        ahead = FrameAhead(label: "com.bddicken.parallax.emoji-storm", fps: fps)
    }

    func start() {}
    func stop() {
        lock.withLock { storms = [] }
        ahead.clear()
    }

    /// Returns false if there are too many going already.
    @discardableResult
    func storm(_ emoji: [String], at time: Double = hostNow()) -> Bool {
        lock.withLock {
            storms.removeAll { $0.isOver(at: time) }
            guard !emoji.isEmpty, storms.count < Self.maxStorms else { return false }
            storms.append(EmojiStorm(emoji: emoji, start: time))
            return true
        }
    }

    func image(at time: Double) -> CIImage? {
        let storms = lock.withLock {
            self.storms.removeAll { $0.isOver(at: time) }
            return self.storms
        }
        guard !storms.isEmpty else {
            ahead.clear()
            return nil
        }
        return ahead.image(at: time) { [self] in draw(storms, at: $0) }
    }

    /// `storms` as of `time`. Always the full canvas, so it lands in place.
    func draw(_ storms: [EmojiStorm], at time: Double) -> CIImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        for storm in storms {
            let images = storm.emoji.map(glyph)
            for s in storm.sprites(at: time, aspect: size.width / size.height) {
                guard let image = images[s.emoji] else { continue }
                let side = s.size * size.height
                context.saveGState()
                context.translateBy(x: size.width / 2 + s.x * size.height, y: s.y * size.height)
                context.rotate(by: s.angle)
                context.setAlpha(s.alpha)
                context.draw(image, in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
                context.restoreGState()
            }
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// The emoji as a square picture, drawn once.
    private func glyph(_ emoji: String) -> CGImage? {
        if let image = glyphs[emoji] { return image }
        let side = 160
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // The emoji font, so a bare ❤ comes out red rather than as text.
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, CGFloat(side) * 0.78, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [.font: font]))
        let bounds = CTLineGetImageBounds(line, context)
        context.textPosition = CGPoint(x: CGFloat(side) / 2 - bounds.midX, y: CGFloat(side) / 2 - bounds.midY)
        CTLineDraw(line, context)
        // A long stream could see a lot of different ones.
        if glyphs.count > 60 { glyphs = [:] }
        let image = context.makeImage()
        glyphs[emoji] = image
        return image
    }
}

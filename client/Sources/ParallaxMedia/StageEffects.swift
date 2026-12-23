import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ParallaxCore
import Vision

/// The effects playing over the program. The compositor asks for them every
/// frame; everything about how they look follows from when each started.
final class StageEffects: @unchecked Sendable {
    /// Where the zooms go: your face, if it's been found. In canvas
    /// fractions from the top left.
    struct Focus: Equatable, Sendable {
        var center = CGPoint(x: 0.5, y: 0.5)
        /// Height of the face, or 0 if none was found.
        var faceHeight = 0.0
    }

    private struct Running {
        var start: Double
        var strength: Double
        var seed: UInt64
        /// When it was turned off, for one that stays on.
        var released: Double?
    }

    private let lock = NSLock()
    private var running: [StreamEffect: Running] = [:]
    private var focus = Focus()
    private var caption: CIImage?
    private var confettiAhead = FrameAhead(label: "com.bddicken.parallax.confetti", fps: 60)

    /// Starts `effect`, or starts it again.
    func start(_ effect: StreamEffect, strength: Double, focus: Focus? = nil, caption: CIImage? = nil, at time: Double = hostNow(),
               seed: UInt64 = .random(in: .min ... .max)) {
        lock.withLock {
            prune(at: time)
            if let focus { self.focus = focus }
            if effect == .freezeFrame { self.caption = caption }
            var start = time
            // Again while zoomed in holds it longer instead of jumping out.
            if effect == .punchIn, let r = running[effect], time - r.start > EffectFrame.punchAttack { start -= EffectFrame.punchAttack }
            running[effect] = Running(start: start, strength: strength, seed: seed)
        }
        if effect == .confetti { confettiAhead.clear() }
    }

    /// Eases out an effect that stays on.
    func release(_ effect: StreamEffect, at time: Double = hostNow()) {
        lock.withLock { if running[effect]?.released == nil { running[effect]?.released = time } }
    }

    /// Everything off, now.
    func stop() {
        lock.withLock { running = [:] }
        confettiAhead.clear()
    }

    func setFPS(_ fps: Int) {
        lock.withLock { confettiAhead = FrameAhead(label: "com.bddicken.parallax.confetti", fps: fps) }
    }

    /// What to do to the frame at `time`, or nil if nothing's playing.
    func frame(at time: Double) -> EffectFrame? {
        lock.withLock {
            prune(at: time)
            guard !running.isEmpty else { return nil }
            var frame = EffectFrame(focus: focus, caption: caption)
            for (effect, r) in running {
                frame.playing[effect] = EffectFrame.Playing(time: time - r.start, strength: r.strength, seed: r.seed,
                                                            releasedFor: r.released.map { time - $0 })
            }
            return frame
        }
    }

    /// Paper flying over everything, at the canvas size.
    func confetti(_ frame: EffectFrame, at time: Double, canvas: CGRect) -> CIImage? {
        guard let playing = frame.playing[.confetti] else { return nil }
        let start = time - playing.time
        let confetti = Confetti(seed: playing.seed, strength: playing.strength)
        // Drawn at most 1080 high, like the emoji storm.
        let scale = min(1, 1080 / canvas.height)
        let size = CGSize(width: (canvas.width * scale).rounded(), height: (canvas.height * scale).rounded())
        let ahead = lock.withLock { confettiAhead }
        return ahead.image(at: time) { confetti.draw(at: $0 - start, size: size) }?
            .transformed(by: CGAffineTransform(scaleX: canvas.width / size.width, y: canvas.height / size.height))
    }

    private func prune(at time: Double) {
        running = running.filter { effect, r in
            if let released = r.released { return time - released < EffectFrame.dramaticRelease }
            return effect.seconds.map { time - r.start < $0 } ?? true
        }
    }
}

/// The effects on one frame.
struct EffectFrame {
    struct Playing {
        /// Seconds since it started.
        var time: Double
        var strength: Double
        var seed: UInt64
        /// Seconds since it was turned off, for one that stays on.
        var releasedFor: Double?
    }

    static let punchAttack = 0.16
    static let dramaticRelease = 0.6

    var playing: [StreamEffect: Playing] = [:]
    var focus = StageEffects.Focus()
    var caption: CIImage?

    /// Whether the scene itself changes, not only what's drawn over it.
    var changesScene: Bool { playing.keys.contains { $0 != .confetti } }

    /// `scene` with the effects on it. `photo` is the scene as it was when
    /// the freeze frame started.
    func apply(to scene: CIImage, canvas: CGRect, photo: CIImage?) -> CIImage {
        var image = scene
        if let p = playing[.freezeFrame], let photo { image = freeze(image, photo: photo, p, canvas: canvas) }
        if let p = playing[.punchIn] { image = punchIn(image, p, canvas: canvas) }
        if let p = playing[.dramatic] { image = dramatic(image, p, canvas: canvas) }
        if let p = playing[.shake] { image = shake(image, p, canvas: canvas) }
        if let p = playing[.glitch] { image = glitch(image, p, canvas: canvas) }
        return image
    }

    // MARK: Shake

    private func shake(_ image: CIImage, _ p: Playing, canvas: CGRect) -> CIImage {
        let left = max(0, 1 - p.time / StreamEffect.shake.seconds!)
        let a = p.strength * left * left
        var random = SeededRandom(p.seed)
        func wave(_ hertz: Double) -> Double {
            let phase = Double.random(in: 0..<(2 * .pi), using: &random)
            return sin(2 * .pi * hertz * p.time + phase)
        }
        let dx = canvas.height * 0.03 * a * (wave(8) + 0.5 * wave(13)) / 1.5
        let dy = canvas.height * 0.024 * a * (wave(9) + 0.5 * wave(14)) / 1.5
        // Zoomed in a touch, so the edges stay out of sight.
        return Self.moved(image, scale: 1 + 0.09 * a, angle: 0.02 * a * wave(7), dx: dx, dy: dy, canvas: canvas)
    }

    // MARK: Punch-in

    private func punchIn(_ image: CIImage, _ p: Playing, canvas: CGRect) -> CIImage {
        let end = StreamEffect.punchIn.seconds!, out = 0.3
        let amount: Double
        if p.time < Self.punchAttack {
            amount = Self.overshoot(p.time / Self.punchAttack)
        } else if p.time < end - out {
            // Still creeping in, so it doesn't look stuck.
            amount = 1 + 0.06 * (p.time - Self.punchAttack)
        } else {
            amount = (1 + 0.06 * (end - out - Self.punchAttack)) * (1 - Self.ease((p.time - end + out) / out))
        }
        // Enough for the face to fill almost half the height.
        let full = focus.faceHeight > 0 ? min(3.6, max(1.5, 0.45 / focus.faceHeight)) : 1.6
        return zoomed(image, by: 1 + (full - 1) * min(1.15, 0.6 + 0.4 * p.strength) * amount, full: full, canvas: canvas)
    }

    // MARK: Dramatic

    private func dramatic(_ image: CIImage, _ p: Playing, canvas: CGRect) -> CIImage {
        let on = Self.ease(p.time / 1.0) * (1 - Self.ease((p.releasedFor ?? 0) / Self.dramaticRelease))
        let full = 1 + 0.3 * p.strength
        var image = zoomed(image, by: 1 + (full - 1) * Self.ease(p.time / 7) * on, full: full, canvas: canvas)
        let color = CIFilter.colorControls()
        color.inputImage = image
        color.saturation = Float(1 - on)
        // Gentle, or a dark editor's background goes solid black.
        color.contrast = Float(1 + 0.08 * on)
        image = color.outputImage ?? image
        // Dark toward the corners.
        let vignette = CIFilter.radialGradient()
        vignette.center = CGPoint(x: canvas.midX, y: canvas.midY)
        vignette.radius0 = Float(canvas.height * 0.42)
        vignette.radius1 = Float(hypot(canvas.width, canvas.height) * 0.56)
        vignette.color0 = CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        vignette.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: min(0.9, 0.75 * p.strength) * on)
        if let v = vignette.outputImage { image = v.cropped(to: canvas).composited(over: image) }
        // Film bars.
        let bar = canvas.height * 0.11 * on
        for y in [canvas.minY, canvas.maxY - bar] where bar > 0 {
            image = CIImage(color: .black).cropped(to: CGRect(x: canvas.minX, y: y, width: canvas.width, height: bar)).composited(over: image)
        }
        return image.cropped(to: canvas)
    }

    // MARK: Glitch

    private func glitch(_ image: CIImage, _ p: Playing, canvas: CGRect) -> CIImage {
        let step = Int(p.time * Glitch.stepsPerSecond)
        var random = SeededRandom(p.seed &+ UInt64(step) &* 7919)
        // Every so often it catches its breath.
        if step > 0, Double.random(in: 0..<1, using: &random) < 0.2 { return image }
        let left = 1 - 0.6 * p.time / StreamEffect.glitch.seconds!
        let split = canvas.width * 0.012 * p.strength * left * (Bool.random(using: &random) ? 1 : -1)
        // Red one way, blue the other. Only where things are moves, not how
        // bright they are, so it never flashes.
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, dx: CGFloat) -> CIImage {
            image.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: 0)).cropped(to: canvas)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ])
        }
        let whole = channel(1, 0, 0, dx: split)
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: channel(0, 1, 0, dx: 0)])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: channel(0, 0, 1, dx: -split)])
        var out = whole
        for _ in 0..<5 {
            let height = canvas.height * .random(in: 0.02...0.13, using: &random)
            let strip = CGRect(x: canvas.minX, y: canvas.minY + .random(in: 0...(canvas.height - height), using: &random),
                               width: canvas.width, height: height)
            let dx = canvas.width * .random(in: -0.09...0.09, using: &random) * p.strength * left
            out = whole.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: 0)).cropped(to: strip).composited(over: out)
        }
        return out.cropped(to: canvas)
    }

    // MARK: Freeze frame

    private func freeze(_ image: CIImage, photo: CIImage, _ p: Playing, canvas: CGRect) -> CIImage {
        let end = StreamEffect.freezeFrame.seconds!, out = 0.35
        let settle = Self.overshoot(min(1, p.time / 0.4), by: 0.9)
        let on = min(1, max(0, settle))
        // The live picture carries on behind, blurred and dark.
        let backdrop = BackdropEffect(blur: 26 * on, saturation: 0.8, brightness: 1 - 0.6 * on).apply(to: image, in: canvas, canvasHeight: canvas.height)

        let border = canvas.height * 0.026 * on
        let foot = caption == nil ? border : canvas.height * 0.15 * on
        let paper = CGRect(x: canvas.minX - border, y: canvas.minY - foot, width: canvas.width + border * 2, height: canvas.height + border + foot)
        var card = photo.composited(over: CIImage(color: CIColor(red: 0.97, green: 0.96, blue: 0.94)).cropped(to: paper))
        if let caption {
            // Fills the strip below the photo, whatever the canvas size.
            let room = CGRect(x: canvas.minX, y: canvas.minY - foot * 0.92, width: canvas.width, height: foot * 0.84)
            let s = min(room.height / caption.extent.height, room.width / caption.extent.width)
            if s > 0.001 {
                let placed = caption.transformed(by: CGAffineTransform(translationX: -caption.extent.midX, y: -caption.extent.midY)
                    .concatenating(CGAffineTransform(scaleX: s, y: s))
                    .concatenating(CGAffineTransform(translationX: room.midX, y: room.midY)))
                card = placed.composited(over: card)
            }
        }
        let scale = 1 - 0.32 * settle, angle = (p.seed & 1 == 0 ? 0.055 : -0.055) * settle * min(1.3, p.strength)
        let turn = CGAffineTransform(translationX: -paper.midX, y: -paper.midY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(rotationAngle: angle))
            .concatenating(CGAffineTransform(translationX: canvas.midX, y: canvas.midY))
        let shadow = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45 * on)).cropped(to: paper)
            .transformed(by: turn).transformed(by: CGAffineTransform(translationX: canvas.height * 0.012, y: -canvas.height * 0.016))
        var result = card.transformed(by: turn).composited(over: shadow.composited(over: backdrop)).cropped(to: canvas)
        // The camera's flash, once.
        let flash = 0.8 * pow(max(0, 1 - p.time / 0.4), 2)
        if flash > 0 {
            result = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: flash)).cropped(to: canvas).composited(over: result)
        }
        guard p.time > end - out else { return result }
        return result.faded(1 - Self.ease((p.time - end + out) / out)).composited(over: image)
    }

    /// The freeze frame's caption, handwritten.
    static func captionImage(_ text: String) -> CIImage? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let font = CTFontCreateWithName("MarkerFelt-Wide" as CFString, 110, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: CGColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 1),
        ]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        guard let context = CGContext(data: nil, width: min(8000, Int(width) + 40), height: Int(ascent + descent) + 10, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.textPosition = CGPoint(x: 20, y: descent + 5)
        CTLineDraw(line, context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    // MARK: Moving the picture

    /// `image` magnified `scale` times, moving toward the focus until it's
    /// centered at `full`, but never past the picture's edges.
    private func zoomed(_ image: CIImage, by scale: Double, full: Double, canvas: CGRect) -> CIImage {
        guard scale > 1.0001 else { return image }
        let view = Self.view(scale: scale, full: full, focus: focus.center, canvas: canvas)
        return image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -view.minX, y: -view.minY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: canvas.minX, y: canvas.minY)))
            .cropped(to: canvas)
    }

    /// The part of the canvas that shows.
    static func view(scale: Double, full: Double, focus: CGPoint, canvas: CGRect) -> CGRect {
        let toward = full > 1 ? min(1, (scale - 1) / (full - 1)) : 0
        let w = canvas.width / scale, h = canvas.height / scale
        // Focus is from the top left; Core Image is from the bottom left.
        let target = CGPoint(x: canvas.minX + focus.x * canvas.width, y: canvas.maxY - focus.y * canvas.height)
        let x = canvas.midX + (target.x - canvas.midX) * toward, y = canvas.midY + (target.y - canvas.midY) * toward
        return CGRect(x: min(max(x - w / 2, canvas.minX), canvas.maxX - w), y: min(max(y - h / 2, canvas.minY), canvas.maxY - h), width: w, height: h)
    }

    private static func moved(_ image: CIImage, scale: Double, angle: Double, dx: Double, dy: Double, canvas: CGRect) -> CIImage {
        image.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -canvas.midX, y: -canvas.midY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(rotationAngle: angle))
                .concatenating(CGAffineTransform(translationX: canvas.midX + dx, y: canvas.midY + dy)))
            .cropped(to: canvas)
    }

    private static func ease(_ x: Double) -> Double {
        let x = min(1, max(0, x))
        return x * x * (3 - 2 * x)
    }

    /// 0 to 1, going a little past before settling.
    private static func overshoot(_ x: Double, by amount: Double = 1.4) -> Double {
        let y = min(1, max(0, x)) - 1
        return 1 + (amount + 1) * y * y * y + amount * y * y
    }
}

/// Finds your face in the program, for the zooms.
enum FaceFinder {
    /// The biggest face within `cameras` (canvas fractions from the top
    /// left), so faces in a video on your screen don't count. Without one,
    /// where a face usually is in the biggest camera.
    static func focus(in frame: CVPixelBuffer?, cameras: [CGRect]) -> StageEffects.Focus {
        guard let camera = cameras.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return .init() }
        var faces: [CGRect] = []
        if let frame {
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cvPixelBuffer: frame).perform([request])
            faces = (request.results ?? []).map(\.boundingBox)
                .map { CGRect(x: $0.minX, y: 1 - $0.maxY, width: $0.width, height: $0.height) }
        }
        return pick(faces, cameras: cameras, fallback: camera)
    }

    static func pick(_ faces: [CGRect], cameras: [CGRect], fallback camera: CGRect) -> StageEffects.Focus {
        let yours = faces.filter { face in cameras.contains { $0.contains(CGPoint(x: face.midX, y: face.midY)) } }
        if let face = yours.max(by: { $0.height < $1.height }) {
            return .init(center: CGPoint(x: face.midX, y: face.midY), faceHeight: face.height)
        }
        let visible = camera.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return .init(center: CGPoint(x: visible.midX, y: visible.minY + visible.height * 0.42), faceHeight: visible.height * 0.35)
    }
}

/// Paper shot in from both sides, fluttering down. Where each piece is
/// depends only on the time since it started.
struct Confetti: Sendable {
    struct Piece: Equatable {
        /// In canvas heights: x from the middle, y from the bottom.
        var x: Double, y: Double
        var width: Double, height: Double
        var angle: Double
        /// 1 is face on, 0 edge on; negative shows the back.
        var facing: Double
        var color: Int
        var alpha: Double
    }

    private struct Shot {
        var side: Double, delay: Double, vx: Double, vy: Double, y: Double
        var size: Double, spin: Double, phase: Double, turn: Double, sway: Double, color: Int
    }

    static let colors: [(CGFloat, CGFloat, CGFloat)] = [
        (1, 0.27, 0.35), (1, 0.72, 0.15), (0.25, 0.82, 0.45), (0.2, 0.62, 1), (0.66, 0.4, 1), (1, 0.45, 0.75), (1, 1, 1),
    ]
    private let shots: [Shot]

    init(seed: UInt64, strength: Double = 1) {
        var random = SeededRandom(seed)
        shots = (0..<Int(190 * strength)).map { i in
            let angle = Double.random(in: 0.55...1.3, using: &random), speed = Double.random(in: 0.9...3.1, using: &random)
            let side: Double = i.isMultiple(of: 2) ? -1 : 1
            return Shot(side: side, delay: (side > 0 ? 0.07 : 0) + .random(in: 0...0.12, using: &random),
                        vx: -side * cos(angle) * speed * 1.25, vy: sin(angle) * speed, y: .random(in: 0.12...0.24, using: &random),
                        size: .random(in: 0.011...0.021, using: &random), spin: .random(in: 4...13, using: &random),
                        phase: .random(in: 0..<(2 * .pi), using: &random), turn: .random(in: -4...4, using: &random),
                        sway: .random(in: 0.01...0.035, using: &random), color: .random(in: 0..<Self.colors.count, using: &random))
        }
    }

    func pieces(at time: Double, aspect: Double) -> [Piece] {
        let end = StreamEffect.confetti.seconds!
        // The air stops a piece quickly; then it drifts down.
        let drag = 1.7, gravity = 0.72
        return shots.compactMap { s in
            let t = time - s.delay
            guard t > 0, time < end else { return nil }
            let slowed = (1 - exp(-drag * t)) / drag
            let x = s.side * (aspect / 2 + 0.02) + s.vx * slowed + s.sway * sin(t * 3 + s.phase) * min(1, t)
            let y = s.y + (s.vy + gravity / drag) * slowed - gravity / drag * t
            return Piece(x: x, y: y, width: s.size, height: s.size * 1.7, angle: s.phase + s.turn * t, facing: cos(s.spin * t + s.phase),
                         color: s.color, alpha: min(1, (end - time) / 0.6))
        }
    }

    func draw(at time: Double, size: CGSize) -> CIImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        for p in pieces(at: time, aspect: size.width / size.height) {
            let c = Self.colors[p.color], shade = 0.72 + 0.28 * p.facing
            context.saveGState()
            context.translateBy(x: size.width / 2 + p.x * size.height, y: p.y * size.height)
            context.rotate(by: p.angle)
            context.scaleBy(x: 1, y: max(0.12, abs(p.facing)))
            context.setFillColor(CGColor(srgbRed: c.0 * shade, green: c.1 * shade, blue: c.2 * shade, alpha: p.alpha))
            let w = p.width * size.height, h = p.height * size.height
            context.fill(CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            context.restoreGState()
        }
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}

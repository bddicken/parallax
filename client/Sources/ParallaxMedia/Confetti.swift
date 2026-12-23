import CoreImage
import CoreImage.CIFilterBuiltins
import ParallaxCore
import simd

/// Two party poppers going off at the bottom corners: paper, foil, and
/// streamers shot up fast, stopped by the air, then tumbling down. Where
/// each piece is depends only on the time since they went off.
struct Confetti: Sendable {
    /// One piece of paper. Lengths are in canvas heights, x from the middle
    /// and y from the bottom.
    struct Piece {
        var center: SIMD2<Double>
        /// How far it moves while the shutter's open.
        var smear: SIMD2<Double>
        var size: SIMD2<Double>
        /// Which way it's turned: x across it, y along it, z out of its face.
        var turn: simd_quatd
        /// Paper is never quite flat.
        var bend: Double
        var color: Int
        var alpha: Double
        /// So close to the camera that it's out of focus.
        var isNear: Bool
    }

    /// What's the same for anything shot out: fast at first, then falling
    /// at a steady speed.
    private struct Flight {
        var side: Double, delay: Double, from: Double
        var velocity: SIMD2<Double>
        var drag: Double, fall: Double

        func position(at t: Double, aspect: Double) -> SIMD2<Double> {
            let slowed = (1 - exp(-drag * t)) / drag
            // Reaches the middle of a tall canvas or a wide one alike.
            let x = side * (aspect / 2 + 0.01) + velocity.x * slowed * aspect / (16 / 9)
            return SIMD2(x, from + velocity.y * slowed - fall * (t - slowed))
        }
    }

    private struct Shot {
        var flight: Flight
        var size: SIMD2<Double>
        var spin: Double, tumble: Double, turn: Double, phase: SIMD3<Double>
        var sway: Double, bend: Double, color: Int, isNear: Bool
    }

    private struct Streamer {
        var flight: Flight
        var length: Double, width: Double, curl: Double, turns: Double, phase: Double, color: Int
    }

    private struct Color {
        var rgb: SIMD3<Double>
        /// Foil flashes as it turns; paper hardly changes.
        var isFoil = false
    }

    private static let colors: [Color] = [
        Color(rgb: [0.91, 0.16, 0.22]), Color(rgb: [0.98, 0.62, 0.09]), Color(rgb: [0.99, 0.83, 0.16]), Color(rgb: [0.16, 0.68, 0.36]),
        Color(rgb: [0.11, 0.49, 0.88]), Color(rgb: [0.52, 0.27, 0.8]), Color(rgb: [0.95, 0.36, 0.62]), Color(rgb: [0.95, 0.95, 0.93]),
        Color(rgb: [0.93, 0.7, 0.24], isFoil: true), Color(rgb: [0.93, 0.7, 0.24], isFoil: true), Color(rgb: [0.78, 0.8, 0.84], isFoil: true),
    ]
    /// Above, a little to the right, and in front.
    private static let light = simd_normalize(SIMD3(0.35, 0.8, 0.6))
    private static let shine = simd_normalize(light + SIMD3(0, 0, 1))
    /// As a 60 fps camera's would be.
    private static let shutter = 1.0 / 110

    private let shots: [Shot]
    private let streamers: [Streamer]

    init(seed: UInt64, strength: Double = 1) {
        var random = SeededRandom(seed)
        func flight(_ i: Int, reach: ClosedRange<Double>, fall: ClosedRange<Double>, scale: Double = 1) -> Flight {
            let side: Double = i.isMultiple(of: 2) ? -1 : 1
            let angle = Double.random(in: 0.5...1.38, using: &random), drag = Double.random(in: 3.2...5.2, using: &random)
            let speed = Double.random(in: reach, using: &random) * drag * scale
            return Flight(side: side, delay: (side > 0 ? 0.07 : 0) + .random(in: 0...0.07, using: &random), from: .random(in: -0.02...0.05, using: &random),
                          velocity: SIMD2(-side * cos(angle), sin(angle)) * speed, drag: drag, fall: .random(in: fall, using: &random) * scale)
        }
        shots = (0..<Int(640 * strength)).map { i in
            // Mostly a few meters off, a few right by the camera.
            let isNear = i % 26 < 2
            let scale = isNear ? Double.random(in: 2.6...4, using: &random) : .random(in: 0.55...1.25, using: &random)
            let width = Double.random(in: 0.0075...0.0105, using: &random) * scale
            return Shot(flight: flight(i, reach: 0.25...1.6, fall: 0.15...0.32, scale: isNear ? 1.3 : 0.75 + scale * 0.25),
                        size: SIMD2(width, width * .random(in: 1.3...2.6, using: &random)),
                        spin: .random(in: 5...15, using: &random) * (Bool.random(using: &random) ? 1 : -1), tumble: .random(in: 0.8...3.5, using: &random),
                        turn: .random(in: -1.6...1.6, using: &random),
                        phase: SIMD3(.random(in: 0..<(2 * .pi), using: &random), .random(in: 0..<(2 * .pi), using: &random), .random(in: 0..<(2 * .pi), using: &random)),
                        sway: .random(in: 0.008...0.03, using: &random), bend: .random(in: 0.05...0.5, using: &random),
                        color: .random(in: 0..<Self.colors.count, using: &random), isNear: isNear)
        }
        streamers = (0..<max(4, Int(12 * strength))).map { i in
            Streamer(flight: flight(i, reach: 0.6...1.2, fall: 0.16...0.24), length: .random(in: 0.16...0.34, using: &random),
                     width: .random(in: 0.006...0.009, using: &random), curl: .random(in: 0.008...0.016, using: &random),
                     turns: .random(in: 4...8, using: &random), phase: .random(in: 0..<(2 * .pi), using: &random),
                     color: .random(in: 0..<Self.colors.count, using: &random))
        }
    }

    // MARK: Where everything is

    private static func alpha(at time: Double) -> Double { min(1, max(0, (StreamEffect.confetti.seconds - time) / 0.8)) }

    func pieces(at time: Double, aspect: Double) -> [Piece] {
        let alpha = Self.alpha(at: time)
        guard alpha > 0 else { return [] }
        return shots.compactMap { s in
            let t = time - s.flight.delay
            guard t > 0 else { return nil }
            func place(_ t: Double) -> SIMD2<Double> {
                // Slips sideways as it tips over, the way paper does.
                let slip = s.sway * min(1, t * 1.5) * (sin(s.tumble * t + s.phase.y) + 0.4 * sin(s.tumble * 2.3 * t + s.phase.z))
                return s.flight.position(at: t, aspect: aspect) + SIMD2(slip, abs(slip) * 0.3)
            }
            let center = place(t)
            let reach = max(s.size.x, s.size.y)
            guard center.y > -reach, center.y < 1 + reach * 2, abs(center.x) < aspect / 2 + reach * 2 else { return nil }
            // Spins faster while it's still being thrown.
            let spun = s.spin * (t + 0.5 * (1 - exp(-3 * t)))
            let turn = simd_quatd(angle: s.phase.z + s.turn * t, axis: SIMD3(0, 0, 1))
                * simd_quatd(angle: 0.9 * sin(s.tumble * t + s.phase.y), axis: SIMD3(1, 0, 0))
                * simd_quatd(angle: spun + s.phase.x, axis: SIMD3(0, 1, 0))
            return Piece(center: center, smear: center - place(max(0, t - Self.shutter)), size: s.size, turn: turn, bend: s.bend,
                         color: s.color, alpha: alpha, isNear: s.isNear)
        }
    }

    // MARK: Drawing

    func draw(at time: Double, size: CGSize) -> CIImage? {
        let aspect = size.width / size.height
        let pieces = pieces(at: time, aspect: aspect)
        let sharp = Self.image(size) { context in
            drawSmoke(at: time, aspect: aspect, in: context)
            for s in streamers { draw(s, at: time, aspect: aspect, in: context) }
            for p in pieces where !p.isNear { Self.draw(p, in: context) }
        }
        guard let sharp else { return nil }
        guard pieces.contains(where: \.isNear) else { return sharp }
        // Out of focus, so a quarter of the detail is plenty.
        let small = CGSize(width: (size.width / 4).rounded(), height: (size.height / 4).rounded())
        guard let near = Self.image(small, { context in for p in pieces where p.isNear { Self.draw(p, in: context) } }) else { return sharp }
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = near
        blur.radius = Float(small.height * 0.005)
        let bounds = CGRect(origin: .zero, size: size)
        return (blur.outputImage ?? near).transformed(by: CGAffineTransform(scaleX: size.width / small.width, y: size.height / small.height))
            .composited(over: sharp).cropped(to: bounds)
    }

    /// Draws in canvas heights, from the middle of the bottom edge.
    private static func image(_ size: CGSize, _ draw: (CGContext) -> Void) -> CIImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.translateBy(x: size.width / 2, y: 0)
        context.scaleBy(x: size.height, y: size.height)
        draw(context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// `color` as the light catches a surface facing `normal`.
    private static func lit(_ color: Int, normal: SIMD3<Double>, alpha: Double) -> CGColor {
        let c = colors[color]
        let n = normal.z < 0 ? -normal : normal
        // Lit from behind, paper glows a little.
        let facing = simd_dot(n, light), diffuse = facing > 0 ? facing : -facing * 0.35
        let glint = pow(max(0, simd_dot(n, shine)), c.isFoil ? 24 : 10)
        let shade = c.isFoil ? 0.38 + 0.6 * diffuse : 0.58 + 0.44 * diffuse
        let white = glint * (c.isFoil ? 0.85 : 0.12)
        let rgb = simd_clamp(c.rgb * shade * (1 - white) + SIMD3(repeating: white), SIMD3(repeating: 0), SIMD3(repeating: 1))
        return CGColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: alpha)
    }

    private static func draw(_ p: Piece, in context: CGContext) {
        let across = p.turn.act(SIMD3(p.size.x / 2, 0, 0))
        // Folded gently across the middle, so the halves catch the light
        // differently.
        let halves = [1.0, -1.0].map { end -> (tip: SIMD3<Double>, normal: SIMD3<Double>) in
            let fold = simd_quatd(angle: end * p.bend, axis: SIMD3(1, 0, 0))
            return (p.turn.act(fold.act(SIMD3(0, end * p.size.y / 2, 0))), p.turn.act(fold.act(SIMD3(0, 0, 1))))
        }
        func corners(_ half: SIMD3<Double>, at c: SIMD2<Double>) -> [CGPoint] {
            [(-1.0, 0.0), (1, 0), (1, 1), (-1, 1)].map { CGPoint(x: c.x + $0.0 * across.x + $0.1 * half.x, y: c.y + $0.0 * across.y + $0.1 * half.y) }
        }
        let moved = simd_length(p.smear), width = min(p.size.x, p.size.y)
        guard moved > width * 0.5 else {
            for half in halves {
                context.setFillColor(lit(p.color, normal: half.normal, alpha: p.alpha))
                context.addLines(between: corners(half.tip, at: p.center))
                context.fillPath()
            }
            return
        }
        // Moving fast, it's a streak: everywhere it was, but fainter.
        context.setFillColor(lit(p.color, normal: halves[0].normal, alpha: p.alpha * max(0.3, min(1, 1.5 * width / (width + moved)))))
        context.addLines(between: hull(halves.flatMap { corners($0.tip, at: p.center) + corners($0.tip, at: p.center - p.smear) }))
        context.fillPath()
    }

    /// The outline around `points`.
    private static func hull(_ points: [CGPoint]) -> [CGPoint] {
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func side(_ points: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in points {
                while out.count > 1, case let (a, b) = (out[out.count - 2], out[out.count - 1]),
                      (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) <= 0 { out.removeLast() }
                out.append(p)
            }
            return out.dropLast()
        }
        return side(sorted) + side(sorted.reversed())
    }

    /// A curled ribbon, its tail trailing behind and then above it.
    private func draw(_ s: Streamer, at time: Double, aspect: Double, in context: CGContext) {
        let t = time - s.flight.delay, alpha = Self.alpha(at: time)
        guard t > 0, alpha > 0 else { return }
        let count = 72, hang = 1 - exp(-1.6 * t)
        let points = (0...count).map { i -> (at: SIMD2<Double>, normal: SIMD3<Double>) in
            let along = Double(i) / Double(count)
            let path = s.flight.position(at: max(0, t - 0.09 * along), aspect: aspect)
            let around = along * s.turns * 2 * .pi + s.phase + t * 2.2
            // Swings as it comes down.
            let swing = 0.05 * along * sin(t * 2.1 + s.phase + along * 2) * hang
            let curl = SIMD2(cos(around), 0.45 * sin(around)) * s.curl * min(1, t * 5)
            return (path + SIMD2(swing, along * s.length * hang) + curl, simd_normalize(SIMD3(cos(around), 0.35, sin(around))))
        }
        for (a, b) in zip(points, points.dropFirst()) {
            // Paper on edge looks thinner. Overlaps the next bit, so no gaps show.
            let half = SIMD2(0, s.width / 2 * (0.45 + 0.55 * abs(a.normal.z)))
            let end = b.at + (b.at - a.at) * 0.3
            context.setFillColor(Self.lit(s.color, normal: a.normal, alpha: alpha))
            context.addLines(between: [a.at - half, end - half, end + half, a.at + half].map { CGPoint(x: $0.x, y: $0.y) })
            context.fillPath()
        }
    }

    /// The puff out of each popper.
    private func drawSmoke(at time: Double, aspect: Double, in context: CGContext) {
        for (side, start) in [(-1.0, 0.0), (1.0, 0.07)] {
            let t = time - start
            guard t > 0, t < 0.9 else { continue }
            let grown = 1 - exp(-6 * t), fade = pow(1 - t / 0.9, 2)
            for i in 0..<4 {
                let out = Double(i) * 0.05 * grown
                let center = CGPoint(x: side * (aspect / 2 - out * 1.1), y: 0.02 + out * 1.5 + 0.03 * t)
                let colors = [CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 0.3 * fade), CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 0)]
                guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil) else { continue }
                context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                                           endRadius: (0.05 + 0.025 * Double(i)) * (0.4 + grown), options: [])
            }
        }
    }
}

import Foundation

/// The effects' sounds, made from scratch here rather than sampled, so
/// there's nothing to license and nothing for a platform to flag. Each is
/// timed to its effect's picture. (Dramatic's is a stand-in: ParallaxMedia
/// plays it with macOS's orchestra when it can.)
public enum EffectSounds {
    /// Interleaved stereo at 48 kHz, all about as loud as each other.
    public static func samples(for effect: StreamEffect) -> [Float] { all[effect] ?? [] }

    /// Made once, the first time any is needed.
    private static let all: [StreamEffect: [Float]] = Dictionary(uniqueKeysWithValues: StreamEffect.allCases.map { ($0, make($0)) })

    private static func make(_ effect: StreamEffect) -> [Float] {
        switch effect {
        case .shake: boom()
        case .punchIn: whooshAndThud()
        case .dramatic: dunDunDun()
        case .glitch: stutter()
        case .freezeFrame: shutter()
        case .confetti: popsAndCheer()
        }
    }

    // MARK: The sounds

    /// A bomb going off nearby: the blast itself, a fireball whose roar gets
    /// duller as it spreads, debris coming down, and the echo.
    private static func boom() -> [Float] {
        var t = Track(seconds: 3.4)
        // The shock wave, twice: straight at you, then off the ground.
        for (start, gain) in [(0.0, 1.0), (0.028, 0.6)] {
            t.noise(at: start, seconds: 0.06, low: 60, high: 14000, decay: 0.007, gain: gain * 1.6)
            t.sweep(at: start, seconds: 0.25, from: 210, to: 45, settle: 0.02, decay: 0.07, gain: gain * 0.3, drive: 3)
        }
        t.roar(at: 0.002, seconds: 3, gain: 4)
        t.sweep(at: 0.004, seconds: 3, from: 88, to: 30, settle: 0.16, decay: 0.3, gain: 0.25, drive: 2.2)
        // The ground shaking.
        for pan in [-0.7, 0.7] { t.noise(at: 0.004, seconds: 3, low: 28, high: 150, decay: 0.55, gain: 6, pan: pan) }
        var random = SeededRandom(23)
        for _ in 0..<110 {
            // Thick at first, then thinning out.
            let start = 0.06 - 0.55 * log(Double.random(in: 0.012...1, using: &random))
            let low = 350 * pow(12, Double.random(in: 0...1, using: &random))
            t.noise(at: start, seconds: 0.05, low: low, high: low * 2.5, decay: .random(in: 0.002...0.014, using: &random),
                    gain: .random(in: 0.05...0.3, using: &random) * exp(-start / 0.7), pan: .random(in: -0.9...0.9, using: &random))
        }
        t.reverb(size: 1.5, feedback: 0.8, damping: 0.6, gain: 0.1)
        return t.finished(peak: 0.8, drive: 3)
    }

    /// Air rushing past for the zoom, then a deep thud as it lands.
    private static func whooshAndThud() -> [Float] {
        var t = Track(seconds: 1.7)
        t.whoosh(at: 0, seconds: 0.2, from: 400, to: 3800, gain: 0.8)
        t.sweep(at: 0.14, seconds: 1.4, from: 150, to: 46, settle: 0.05, decay: 0.42, gain: 1, drive: 3)
        t.noise(at: 0.14, seconds: 0.08, low: 200, high: 2500, decay: 0.015, gain: 0.5)
        t.echo(delay: 0.09, feedback: 0.35, gain: 0.3)
        return t.finished(peak: 0.45)
    }

    /// Dun, dun, DUNNN: two short hits and a long low one, all diminished.
    private static func dunDunDun() -> [Float] {
        var t = Track(seconds: 3.6)
        let hit: [Double] = [130.81, 155.56, 185.0, 261.63], last: [Double] = [92.5, 110.0, 130.81, 185.0, 46.25]
        t.brass(at: 0, seconds: 0.22, notes: hit, gain: 0.7)
        t.brass(at: 0.27, seconds: 0.22, notes: hit, gain: 0.75)
        t.brass(at: 0.54, seconds: 1.8, notes: last, gain: 1)
        for (start, gain) in [(0.0, 0.5), (0.27, 0.5), (0.54, 0.9)] {
            t.sweep(at: start, seconds: 0.9, from: 90, to: 48, settle: 0.04, decay: 0.25, gain: gain, drive: 1.5)
        }
        t.echo(delay: 0.11, feedback: 0.5, gain: 0.25)
        return t.finished(peak: 0.75)
    }

    /// Broken-up digital tones, changing in step with the picture.
    private static func stutter() -> [Float] {
        var t = Track(seconds: 0.72)
        var random = SeededRandom(11)
        let step = 1 / Glitch.stepsPerSecond
        for i in 0..<Int(0.6 / step) {
            let start = Double(i) * step
            guard Double.random(in: 0..<1, using: &random) > 0.18 else { continue }
            if Bool.random(using: &random) {
                t.square(at: start, seconds: step * 0.8, hertz: [110, 220, 330, 880, 1320, 1760].randomElement(using: &random)!,
                         gain: 0.5, pan: .random(in: -0.8...0.8, using: &random))
            } else {
                t.noise(at: start, seconds: step * 0.7, low: 900, high: 7000, decay: 0.05, gain: 0.7, hold: .random(in: 4...22, using: &random))
            }
        }
        t.sweep(at: 0, seconds: 0.4, from: 90, to: 50, settle: 0.05, decay: 0.12, gain: 0.7, drive: 3)
        return t.finished(peak: 0.6)
    }

    /// A camera's shutter opening and closing, then the flash recharging.
    private static func shutter() -> [Float] {
        var t = Track(seconds: 1.2)
        for (start, gain, low) in [(0.0, 1.0, 1400.0), (0.012, 0.6, 500.0), (0.085, 0.8, 900.0), (0.1, 0.5, 2200.0)] {
            t.noise(at: start, seconds: 0.05, low: low, high: low * 4, decay: 0.008, gain: gain)
        }
        t.sweep(at: 0, seconds: 0.08, from: 260, to: 120, settle: 0.02, decay: 0.02, gain: 0.5, drive: 1)
        t.whine(at: 0.2, seconds: 0.9, from: 2600, to: 6200, gain: 0.035)
        return t.finished(peak: 0.8, drive: 3)
    }

    /// Two party poppers, one each side, and a crowd of kids: "yaaaay!"
    private static func popsAndCheer() -> [Float] {
        var t = Track(seconds: 2.7)
        var random = SeededRandom(5)
        for i in 0..<24 {
            // Little kids, and a few bigger ones underneath.
            let big = i % 5 == 0
            t.yay(at: 0.13 + .random(in: 0...0.16, using: &random), seconds: .random(in: 1.0...1.75, using: &random),
                  hertz: big ? .random(in: 300...360, using: &random) : .random(in: 380...620, using: &random),
                  throat: big ? .random(in: 0.98...1.08, using: &random) : .random(in: 1.12...1.32, using: &random),
                  gain: .random(in: 0.5...1, using: &random), pan: .random(in: -0.9...0.9, using: &random), seed: UInt64(i))
        }
        // Clapping along.
        for _ in 0..<46 {
            let low = Double.random(in: 700...1500, using: &random)
            t.noise(at: .random(in: 0.5...2.1, using: &random), seconds: 0.04, low: low, high: low * 2.2, decay: 0.006,
                    gain: .random(in: 0.4...1.3, using: &random), pan: .random(in: -1...1, using: &random))
        }
        t.reverb(size: 0.7, feedback: 0.7, damping: 0.35, gain: 0.22)
        t.scale(to: 0.75)
        for (start, pan) in [(0.0, -0.7), (0.07, 0.7)] {
            t.noise(at: start, seconds: 0.2, low: 500, high: 6000, decay: 0.028, gain: 1.4, pan: pan)
            t.sweep(at: start, seconds: 0.15, from: 700, to: 140, settle: 0.02, decay: 0.035, gain: 0.6, drive: 1.5, pan: pan)
        }
        return t.finished(peak: 0.75, drive: 1.4)
    }

    /// Puts interleaved stereo in a concert hall, as loud as the other sounds.
    public static func inHall(_ samples: [Float]) -> [Float] {
        var t = Track(samples)
        t.scale(to: 1)
        t.reverb(size: 1.9, feedback: 0.83, damping: 0.3, gain: 0.32)
        return t.finished(peak: 0.8, drive: 1.5)
    }
}

/// The glitch picture and sound change together this often.
public enum Glitch {
    public static let stepsPerSecond = 14.0
}

/// A stereo buffer the sounds are built up in.
private struct Track {
    static let rate = 48000.0
    private var left: [Float], right: [Float]
    private var random = SeededRandom(42)

    init(seconds: Double) {
        left = [Float](repeating: 0, count: Int(seconds * Self.rate))
        right = left
    }

    /// From interleaved stereo.
    init(_ samples: [Float]) {
        left = stride(from: 0, to: samples.count - 1, by: 2).map { samples[$0] }
        right = stride(from: 1, to: samples.count, by: 2).map { samples[$0] }
    }

    /// Adds `make(seconds since start)` from `start`, easing the ends so
    /// nothing clicks.
    private mutating func add(at start: Double, seconds: Double, pan: Double, attack: Double = 0.001, release: Double = 0.01,
                              _ make: (Double) -> Double) {
        let first = Int(start * Self.rate), count = min(Int(seconds * Self.rate), left.count - first)
        let l = Float(cos((pan + 1) * .pi / 4) * 2.0.squareRoot()), r = Float(sin((pan + 1) * .pi / 4) * 2.0.squareRoot())
        for i in 0..<max(0, count) {
            let t = Double(i) / Self.rate
            let edge = min(1, t / attack, (seconds - t) / release)
            let s = Float(make(t) * edge)
            left[first + i] += s * l
            right[first + i] += s * r
        }
    }

    /// A falling tone, like a drum: `settle` is how fast it drops, `decay`
    /// how fast it dies away. `drive` adds harmonics, so small speakers that
    /// can't play the low note still sound like it.
    mutating func sweep(at start: Double, seconds: Double, from: Double, to: Double, settle: Double, decay: Double, gain: Double,
                        drive: Double, pan: Double = 0) {
        var phase = 0.0
        add(at: start, seconds: seconds, pan: pan) { t in
            phase += (to + (from - to) * exp(-t / settle)) / Self.rate
            return tanh(sin(2 * .pi * phase) * drive * exp(-t / decay)) / tanh(drive) * gain
        }
    }

    /// Noise between `low` and `high` hertz. `tremolo` wobbles it that many
    /// times a second; `hold` repeats each sample, for a crushed sound.
    mutating func noise(at start: Double, seconds: Double, low: Double, high: Double, decay: Double, gain: Double,
                        tremolo: Double = 0, hold: Int = 1, pan: Double = 0) {
        var a = 0.0, b = 0.0, c = 0.0, held = 0.0, n = 0
        let ka = 1 - exp(-2 * .pi * high / Self.rate), kb = 1 - exp(-2 * .pi * low / Self.rate)
        var random = random
        add(at: start, seconds: seconds, pan: pan) { t in
            if n % hold == 0 { held = .random(in: -1...1, using: &random) }
            n += 1
            a += (held - a) * ka
            b += (a - b) * ka
            c += (b - c) * kb
            let wobble = tremolo > 0 ? 0.6 + 0.4 * sin(2 * .pi * tremolo * t) : 1
            return (b - c) * exp(-t / decay) * wobble * gain * 2
        }
        self.random = random
    }

    /// Noise through a filter that sweeps up, louder in the middle.
    mutating func whoosh(at start: Double, seconds: Double, from: Double, to: Double, gain: Double) {
        var low = 0.0, band = 0.0
        var random = random
        add(at: start, seconds: seconds, pan: 0) { t in
            let p = t / seconds
            let f = 2 * sin(.pi * from * pow(to / from, p) / Self.rate)
            low += f * band
            band += f * (.random(in: -1...1, using: &random) - low - 0.5 * band)
            return band * sin(.pi * p) * gain
        }
        self.random = random
    }

    /// A chord of slightly out-of-tune saws, brighter at the start of each note.
    mutating func brass(at start: Double, seconds: Double, notes: [Double], gain: Double) {
        for (i, note) in notes.enumerated() {
            for (detune, pan) in [(-0.004, -0.6), (0.0, 0.0), (0.0045, 0.6)] {
                var phase = Double(i) * 0.37, a = 0.0, b = 0.0
                add(at: start, seconds: seconds, pan: pan, attack: 0.012, release: min(0.12, seconds / 3)) { t in
                    phase += note * (1 + detune) / Self.rate
                    let saw = 2 * (phase - (phase + 0.5).rounded(.down))
                    let k = 1 - exp(-2 * .pi * (500 + 2200 * exp(-t / 0.25)) / Self.rate)
                    a += (saw - a) * k
                    b += (a - b) * k
                    return b * exp(-t / max(0.5, seconds * 0.55)) * gain / Double(notes.count)
                }
            }
        }
    }

    mutating func square(at start: Double, seconds: Double, hertz: Double, gain: Double, pan: Double) {
        add(at: start, seconds: seconds, pan: pan) { t in sin(2 * .pi * hertz * t) > 0 ? gain * 0.5 : -gain * 0.5 }
    }

    /// A faint rising electronic tone.
    mutating func whine(at start: Double, seconds: Double, from: Double, to: Double, gain: Double) {
        var phase = 0.0
        add(at: start, seconds: seconds, pan: 0, attack: 0.2, release: 0.3) { t in
            phase += (from + (to - from) * t / seconds) / Self.rate
            return sin(2 * .pi * phase) * gain
        }
    }

    /// A fireball: noise that starts bright and gets duller, different in
    /// each ear, billowing rather than fading evenly.
    mutating func roar(at start: Double, seconds: Double, gain: Double) {
        for pan in [-1.0, 1.0] {
            var a = 0.0, b = 0.0, c = 0.0, billow = 0.0, target = 0.0, rough = 0.0, n = 0
            var random = random
            add(at: start, seconds: seconds, pan: pan, attack: 0.003, release: 0.4) { t in
                if n % 1900 == 0 { target = .random(in: -0.5...0.5, using: &random) }
                n += 1
                billow += (target - billow) * 0.0009
                // Torn by its own turbulence.
                rough += (.random(in: -1...1, using: &random) - rough) * 0.006
                let cutoff = 90 + 7500 * exp(-t / 0.07) + 3500 * exp(-t / 0.6)
                let k = 1 - exp(-2 * .pi * cutoff / Self.rate)
                a += (.random(in: -1...1, using: &random) - a) * k
                b += (a - b) * k
                c += (b - c) * 0.0025  // nothing below hearing
                // Duller noise is quieter; make up for it.
                let level = 0.75 * exp(-t / 0.3) + 0.4 * exp(-t / 0.95)
                return tanh((b - c) * (1 + billow) * max(0, 1 + rough * 20) * level * (1.2 + 900 / cutoff)) * gain * 0.5
            }
            _ = random.next()
            self.random = random
        }
    }

    /// One child shouting "yaaay": a buzzing voice through a mouth that
    /// opens from "ee" to "ay". `throat` is how much shorter than a grown
    /// woman's theirs is.
    mutating func yay(at start: Double, seconds: Double, hertz: Double, throat: Double, gain: Double, pan: Double, seed: UInt64) {
        var random = SeededRandom(seed &+ 900)
        var phase = Double.random(in: 0..<1, using: &random), jitter = 0.0, tilt = 0.0, breath = 0.0, low = 0.0, n = 0
        let rise = Double.random(in: 1.12...1.4, using: &random), wobble = Double.random(in: 4.5...7, using: &random)
        let ee = [370.0, 2700, 3300, 4300], ay = [680.0, 2150, 2950, 4200], end = [480.0, 2500, 3100, 4250]
        let widths = [90.0, 130, 190, 280]
        // Each formant rings at its pitch: y = a x + b y1 + c y2.
        var coefficients = [(a: Double, b: Double, c: Double)](repeating: (0, 0, 0), count: 4)
        var y1 = [0.0, 0, 0, 0], y2 = y1
        add(at: start, seconds: seconds, pan: pan, attack: 0.05, release: 0.28) { t in
            let p = t / seconds
            if n % 48 == 0 {
                jitter += (.random(in: -0.03...0.03, using: &random) - jitter) * 0.25
                let open = min(1, max(0, (t - 0.05) / 0.13)), close = max(0, (p - 0.7) / 0.3)
                for i in 0..<4 {
                    let f = (ee[i] + (ay[i] - ee[i]) * open + (end[i] - ay[i]) * close) * throat
                    let r = exp(-.pi * widths[i] * throat / Self.rate)
                    let c = -r * r, b = 2 * r * cos(2 * .pi * min(f, 9000) / Self.rate)
                    coefficients[i] = (1 - b - c, b, c)
                }
            }
            n += 1
            // Up into the shout, held, then falling away.
            let up = min(1, t / 0.22), fall = max(0, (p - 0.55) / 0.45)
            let pitch = hertz * (0.85 + (rise - 0.85) * up * (2 - up) - 0.42 * fall * fall) * (1 + jitter + 0.012 * sin(2 * .pi * wobble * t))
            let step = pitch / Self.rate
            phase += step
            if phase >= 1 { phase -= 1 }
            // A sawtooth with its corner rounded, so it doesn't alias.
            var saw = 2 * phase - 1
            if phase < step { let x = phase / step; saw -= x + x - x * x - 1 }
            else if phase > 1 - step { let x = (phase - 1) / step; saw -= x * x + x + x + 1 }
            tilt += (saw - tilt) * 0.5
            breath += (.random(in: -1...1, using: &random) - breath) * 0.6
            var y = tilt + breath * 0.2
            for i in 0..<4 {
                let k = coefficients[i], out = k.a * y + k.b * y1[i] + k.c * y2[i]
                y2[i] = y1[i]
                y1[i] = out
                y = out
            }
            // Voices have nothing down low.
            low += (y - low) * 0.03
            return tanh((y - low) * 0.7) * gain * 0.3
        }
    }

    /// Makes the loudest sample `peak`.
    mutating func scale(to peak: Float) {
        let loudest = max(left.map(abs).max() ?? 0, right.map(abs).max() ?? 0)
        guard loudest > 0 else { return }
        for i in left.indices {
            left[i] *= peak / loudest
            right[i] *= peak / loudest
        }
    }

    /// The room it's in (Schroeder's: echoes that feed back, then get
    /// smeared). `size` is how big, `damping` how soft the walls are.
    mutating func reverb(size: Double, feedback: Float, damping: Float, gain: Float) {
        let combs = [1214, 1293, 1390, 1476, 1548, 1623, 1695, 1760], smears = [605, 480, 371, 245]
        let input = zip(left, right).map { ($0 + $1) * 0.5 }
        func wet(_ spread: Int) -> [Float] {
            var out = [Float](repeating: 0, count: input.count)
            for comb in combs {
                var line = [Float](repeating: 0, count: Int(Double(comb) * size) + spread), at = 0, soft: Float = 0
                for i in input.indices {
                    let y = line[at]
                    soft = y * (1 - damping) + soft * damping
                    line[at] = input[i] + soft * feedback
                    at = at + 1 == line.count ? 0 : at + 1
                    out[i] += y * 0.25
                }
            }
            for smear in smears {
                var line = [Float](repeating: 0, count: smear + spread), at = 0
                for i in out.indices {
                    let y = line[at]
                    line[at] = out[i] + y * 0.5
                    out[i] = y - out[i]
                    at = at + 1 == line.count ? 0 : at + 1
                }
            }
            return out
        }
        let l = wet(0), r = wet(25)
        for i in left.indices {
            left[i] += l[i] * gain
            right[i] += r[i] * gain
        }
    }

    /// Repeats that die away, swapping sides.
    mutating func echo(delay: Double, feedback: Float, gain: Float) {
        let d = Int(delay * Self.rate)
        var wetL = [Float](repeating: 0, count: left.count), wetR = wetL
        for i in d..<left.count {
            wetL[i] = right[i - d] + wetR[i - d] * feedback
            wetR[i] = left[i - d] + wetL[i - d] * feedback
        }
        for i in left.indices {
            left[i] += wetL[i] * gain
            right[i] += wetR[i] * gain
        }
    }

    /// `drive` rounds off the tallest peaks and lifts the rest, so a sound
    /// that's mostly one click isn't lost next to a long one.
    func finished(peak: Float, drive: Float = 0.01) -> [Float] {
        let loudest = max(left.map(abs).max() ?? 0, right.map(abs).max() ?? 0)
        guard loudest > 0 else { return [] }
        let fade = 480
        var out = [Float](repeating: 0, count: left.count * 2)
        for i in left.indices {
            let gain = min(1, Float(left.count - 1 - i) / Float(fade)) * peak / tanh(drive)
            out[i * 2] = tanh(left[i] / loudest * drive) * gain
            out[i * 2 + 1] = tanh(right[i] / loudest * drive) * gain
        }
        return out
    }
}

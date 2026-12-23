import Foundation

/// The effects' sounds, made from scratch here rather than sampled, so
/// there's nothing to license and nothing for a platform to flag. Each is
/// timed to its effect's picture.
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
        case .confetti: popsAndHorn()
        }
    }

    // MARK: The sounds

    /// A crack, then a low boom that rumbles as the picture settles.
    private static func boom() -> [Float] {
        var t = Track(seconds: 1.5)
        t.sweep(at: 0, seconds: 1.3, from: 120, to: 34, settle: 0.09, decay: 0.38, gain: 1, drive: 2)
        t.noise(at: 0, seconds: 0.12, low: 300, high: 5000, decay: 0.025, gain: 0.5)
        // The rumble wobbles, like something heavy still moving.
        t.noise(at: 0.02, seconds: 1.3, low: 40, high: 260, decay: 0.4, gain: 1.6, tremolo: 9)
        return t.finished(peak: 0.6)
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
        t.brass(at: 0, seconds: 0.26, notes: hit, gain: 0.7)
        t.brass(at: 0.34, seconds: 0.26, notes: hit, gain: 0.75)
        t.brass(at: 0.68, seconds: 2.3, notes: last, gain: 1)
        for (start, gain) in [(0.0, 0.5), (0.34, 0.5), (0.68, 0.9)] {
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

    /// Two party poppers, one each side, and a party horn.
    private static func popsAndHorn() -> [Float] {
        var t = Track(seconds: 1.9)
        for (start, pan) in [(0.0, -0.7), (0.07, 0.7)] {
            t.noise(at: start, seconds: 0.2, low: 500, high: 6000, decay: 0.028, gain: 1, pan: pan)
            t.sweep(at: start, seconds: 0.15, from: 700, to: 140, settle: 0.02, decay: 0.035, gain: 0.8, drive: 1.5, pan: pan)
        }
        t.horn(at: 0.2, seconds: 0.22, hertz: 392, gain: 0.32)
        t.horn(at: 0.48, seconds: 0.95, hertz: 523.25, gain: 0.36)
        // Paper pattering down.
        var random = SeededRandom(5)
        for _ in 0..<40 {
            t.noise(at: .random(in: 0.3...1.7, using: &random), seconds: 0.02, low: 3000, high: 9000, decay: 0.004,
                    gain: .random(in: 0.02...0.09, using: &random), pan: .random(in: -1...1, using: &random))
        }
        return t.finished(peak: 0.8, drive: 2.5)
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

    /// A paper party horn: a buzzy reed that wavers and sags at the end.
    mutating func horn(at start: Double, seconds: Double, hertz: Double, gain: Double) {
        var phase = 0.0, a = 0.0, slow = 0.0
        add(at: start, seconds: seconds, pan: 0, attack: 0.02, release: 0.05) { t in
            let sag = max(0, t - seconds * 0.75) / (seconds * 0.25)
            phase += hertz * (1 + 0.012 * sin(2 * .pi * 27 * t) - 0.12 * sag * sag) / Self.rate
            let p = phase - phase.rounded(.down)
            a += ((p < 0.22 ? 1.0 : -0.28) - a) * 0.45
            slow += (a - slow) * 0.02
            return (a - slow) * gain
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

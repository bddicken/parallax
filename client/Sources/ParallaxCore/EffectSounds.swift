import Foundation

/// The sounds of machines, made here to fit their pictures. The other
/// effects' are recordings: see `EffectSoundPlayer`.
public enum EffectSounds {
    /// Interleaved stereo at 48 kHz, or nil if the effect's is a recording.
    public static func samples(for effect: StreamEffect) -> [Float]? {
        switch effect {
        case .glitch: stutter()
        case .freezeFrame: shutter()
        case .shake, .punchIn, .dramatic, .confetti: nil
        }
    }

    // MARK: The sounds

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

    /// Noise between `low` and `high` hertz. `hold` repeats each sample, for
    /// a crushed sound.
    mutating func noise(at start: Double, seconds: Double, low: Double, high: Double, decay: Double, gain: Double,
                        hold: Int = 1, pan: Double = 0) {
        var a = 0.0, b = 0.0, c = 0.0, held = 0.0, n = 0
        let ka = 1 - exp(-2 * .pi * high / Self.rate), kb = 1 - exp(-2 * .pi * low / Self.rate)
        var random = random
        add(at: start, seconds: seconds, pan: pan) { t in
            if n % hold == 0 { held = .random(in: -1...1, using: &random) }
            n += 1
            a += (held - a) * ka
            b += (a - b) * ka
            c += (b - c) * kb
            return (b - c) * exp(-t / decay) * gain * 2
        }
        self.random = random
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

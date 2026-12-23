import Foundation
import ParallaxCore

/// Plays effect sounds into the mix. The mixer adds it to the stream,
/// recording, and monitor alike.
final class EffectSoundPlayer: @unchecked Sendable {
    private struct Voice {
        var samples: [Float]
        var gain: Float
        var position = 0
        /// Frames left before it's silent, once it's been stopped.
        var fade: Int?
    }

    /// Long enough not to click.
    private static let fadeFrames = 960
    private let lock = NSLock()
    private var voices: [Voice] = []

    private static let orchestra = OrchestraHit.samples()

    /// `effect`'s sound, made the first time it's needed.
    static func samples(for effect: StreamEffect) -> [Float] {
        if effect == .dramatic, let orchestra { return orchestra }
        return EffectSounds.samples(for: effect)
    }

    func play(_ samples: [Float], gain: Float) {
        guard gain > 0, !samples.isEmpty else { return }
        lock.withLock { voices.append(Voice(samples: samples, gain: gain)) }
    }

    func stop() {
        lock.withLock { for i in voices.indices where voices[i].fade == nil { voices[i].fade = Self.fadeFrames } }
    }

    /// Fills `out` with the next `frames` interleaved stereo frames.
    /// Returns false, leaving it alone, if nothing is playing.
    func render(into out: inout [Float], frames: Int) -> Bool {
        lock.withLock {
            guard !voices.isEmpty else { return false }
            for i in out.indices { out[i] = 0 }
            for v in voices.indices {
                let voice = voices[v]
                let count = min(frames, voice.samples.count / 2 - voice.position)
                for i in 0..<count {
                    var gain = voice.gain
                    if let fade = voice.fade { gain *= max(0, Float(fade - i)) / Float(Self.fadeFrames) }
                    out[i * 2] += voice.samples[(voice.position + i) * 2] * gain
                    out[i * 2 + 1] += voice.samples[(voice.position + i) * 2 + 1] * gain
                }
                voices[v].position += count
                if let fade = voice.fade { voices[v].fade = fade - frames }
            }
            voices.removeAll { $0.position * 2 >= $0.samples.count || ($0.fade ?? 1) <= 0 }
            return true
        }
    }
}

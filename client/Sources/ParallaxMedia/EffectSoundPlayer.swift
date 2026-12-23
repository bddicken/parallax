import AVFoundation
import OSLog
import ParallaxCore

private let log = Logger(subsystem: "com.bddicken.parallax", category: "effects")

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

    private static let sounds: [StreamEffect: [Float]] = Dictionary(uniqueKeysWithValues: StreamEffect.allCases.map {
        ($0, EffectSounds.samples(for: $0) ?? recording($0) ?? [])
    })

    /// `effect`'s sound: interleaved stereo at 48 kHz. They're all loaded
    /// the first time any is needed.
    static func samples(for effect: StreamEffect) -> [Float] { sounds[effect] ?? [] }

    /// Mixed by scripts/make-effect-sounds.py.
    private static func recording(_ effect: StreamEffect) -> [Float]? {
        var folder = Bundle.main.resourceURL?.appending(path: "Sounds")
        #if DEBUG
        // Tests run outside the app.
        if folder.map({ !FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) ?? true {
            folder = URL(filePath: #filePath).appending(path: "../../../Support/Sounds").standardized
        }
        #endif
        guard let folder, let file = try? AVAudioFile(forReading: folder.appending(path: "\(effect.rawValue).m4a")),
              file.processingFormat.sampleRate == 48000, file.processingFormat.channelCount == 2,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let channels = buffer.floatChannelData
        else {
            log.error("No sound for \(effect.rawValue, privacy: .public)")
            return nil
        }
        return (0..<Int(buffer.frameLength) * 2).map { channels[$0 % 2][$0 / 2] }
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

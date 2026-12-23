import AVFoundation
import ParallaxCore

/// The Dramatic effect's "dun, dun, DUNNN", played by the orchestra in
/// macOS's built-in synthesizer, whose instruments are recordings of real
/// ones, and put in a hall.
enum OrchestraHit {
    /// Low strings, brass, and timpani, by General MIDI program.
    private static let sections: [(program: UInt8, notes: Set<Section>, velocity: UInt8)] = [
        (48, [.low, .middle, .high], 118),  // strings
        (44, [.middle, .high], 96),         // strings, shivering
        (43, [.bass], 122),                 // basses
        (58, [.bass], 112),                 // tuba
        (57, [.low], 118),                  // trombones
        (60, [.middle], 112),               // horns
        (61, [.middle, .high], 104),        // brass section
        (47, [.bass, .low], 125),           // timpani
    ]
    private enum Section { case bass, low, middle, high }

    /// C minor twice, then everything drops to a diminished chord on F sharp.
    private static let chords: [(start: Double, seconds: Double, notes: [Section: [UInt8]])] = [
        (0, 0.17, [.bass: [36], .low: [48, 43], .middle: [55, 60, 63], .high: [72]]),
        (0.27, 0.17, [.bass: [36], .low: [48, 43], .middle: [55, 60, 63], .high: [72]]),
        (0.54, 1.5, [.bass: [30], .low: [42, 48], .middle: [51, 57, 60], .high: [66, 69]]),
    ]

    /// Interleaved stereo at 48 kHz, or nil if the synthesizer isn't there.
    static func samples() -> [Float]? {
        guard let dry = try? play(seconds: 3.4), dry.contains(where: { abs($0) > 0.01 }) else { return nil }
        return EffectSounds.inHall(dry)
    }

    private static func play(seconds: Double) throws -> [Float] {
        let format = AVAudioFormat(standardFormatWithSampleRate: AudioFormat.sampleRate, channels: 2)!
        let block: AVAudioFrameCount = 128
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: block)
        let synth = AVAudioUnitMIDIInstrument(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice, componentSubType: kAudioUnitSubType_DLSSynth,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(synth)
        engine.connect(synth, to: engine.mainMixerNode, format: format)
        // Many players at once; keep well clear of clipping.
        engine.mainMixerNode.outputVolume = 0.25
        try engine.start()
        defer { engine.stop() }

        var events: [(time: Double, send: () -> Void)] = []
        for (i, section) in sections.enumerated() {
            // Channel 10 is drums.
            let channel = UInt8(i < 9 ? i : i + 1)
            synth.sendProgramChange(section.program, onChannel: channel)
            synth.sendController(10, withValue: UInt8(34 + i * 60 / sections.count), onChannel: channel)
            for (c, chord) in chords.enumerated() {
                for note in section.notes.flatMap({ chord.notes[$0] ?? [] }) {
                    // Nobody in an orchestra is exactly together.
                    let late = Double((Int(note) * 7 + i * 5) % 12) / 1000
                    let velocity = c == 2 ? section.velocity : section.velocity - 12
                    events.append((chord.start + late, { synth.startNote(note, withVelocity: velocity, onChannel: channel) }))
                    events.append((chord.start + chord.seconds + late, { synth.stopNote(note, onChannel: channel) }))
                }
            }
        }
        // Bass drum under each hit, and a crash on the last.
        for (c, chord) in chords.enumerated() {
            for (note, velocity) in c == 2 ? [(UInt8(35), UInt8(127)), (49, 92)] : [(35, 108)] {
                events.append((chord.start, { synth.startNote(note, withVelocity: velocity, onChannel: 9) }))
            }
        }
        events.sort { $0.time < $1.time }

        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block)!
        // Lets the program changes settle first.
        for _ in 0..<20 { _ = try engine.renderOffline(block, to: buffer) }
        var out: [Float] = [], next = 0
        while Double(out.count / 2) < seconds * AudioFormat.sampleRate {
            let time = Double(out.count / 2) / AudioFormat.sampleRate
            while next < events.count, events[next].time <= time {
                events[next].send()
                next += 1
            }
            guard try engine.renderOffline(block, to: buffer) == .success, let channels = buffer.floatChannelData else { break }
            for i in 0..<Int(buffer.frameLength) {
                out.append(channels[0][i])
                out.append(channels[1][i])
            }
        }
        return out
    }
}

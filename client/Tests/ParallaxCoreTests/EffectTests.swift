import Foundation
import ParallaxCore
import Testing

@Suite struct EffectTests {
    @Test(arguments: StreamEffect.allCases) func everyEffectHasACleanSound(_ effect: StreamEffect) throws {
        let samples = EffectSounds.samples(for: effect)
        let seconds = Double(samples.count / 2) / 48000
        #expect((0.5...4).contains(seconds))
        #expect(samples.allSatisfy { $0.isFinite })
        #expect((0.4...0.81).contains(samples.map(abs).max() ?? 0), "loud enough, without clipping")
        // The loudest 100 ms: none lost, none overpowering. The bomb is the loudest.
        let blocks = stride(from: 0, to: samples.count - 9600, by: 2400).map { start in
            (samples[start..<start + 9600].reduce(0) { $0 + $1 * $1 } / 9600).squareRoot()
        }
        #expect((0.1...0.5).contains(blocks.max() ?? 0))
        #expect(abs(samples[0]) < 0.05 && abs(samples[samples.count - 1]) < 0.001, "no click at either end")
        let mean = samples.reduce(0, +) / Float(samples.count)
        #expect(abs(mean) < 0.02, "no DC offset")
        // Starts right away, in time with the picture.
        let first = try #require(samples.firstIndex { abs($0) > 0.1 })
        #expect(first / 2 < 48000 / 10)
    }

    @Test func everyEffectIsShort() {
        #expect(StreamEffect.allCases.allSatisfy { (0.3...5).contains($0.seconds) })
    }

    @Test func theFreezeFrameHasNoCaptionUntilYouTypeOne() {
        #expect(EffectsSettings().freezeCaption.isEmpty)
    }

    @Test func soundsOffIsSilent() {
        var settings = EffectsSettings()
        #expect(settings.gain > 0)
        settings.soundsOn = false
        #expect(settings.gain == 0)
    }

    @Test func profilesFromBeforeEffectsStillLoad() throws {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Profile())) as? [String: Any])
        json["effects"] = nil
        let old = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: json)).effects
        #expect(old == EffectsSettings())
        json["effects"] = ["strength": 0.5]
        let effects = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: json)).effects
        #expect(effects.strength == 0.5 && effects.soundsOn)
    }
}

import Foundation
import ParallaxCore
import Testing

@Suite struct EffectTests {
    @Test func everyEffectIsShort() {
        #expect(StreamEffect.allCases.allSatisfy { (0.3...6).contains($0.seconds) })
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

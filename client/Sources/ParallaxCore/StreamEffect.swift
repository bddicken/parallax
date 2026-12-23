import Foundation

/// A video effect with a sound, played over the stream from the effects board.
public enum StreamEffect: String, Codable, CaseIterable, Identifiable, Sendable {
    case shake, punchIn, dramatic, glitch, freezeFrame, confetti

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .shake: "Shake"
        case .punchIn: "Punch-in"
        case .dramatic: "Dramatic"
        case .glitch: "Glitch"
        case .freezeFrame: "Freeze Frame"
        case .confetti: "Confetti"
        }
    }

    /// How long it runs. Nil stays on until it's turned off.
    public var seconds: Double? {
        switch self {
        case .shake: 0.9
        case .punchIn: 2.2
        case .dramatic: nil
        case .glitch: 0.6
        case .freezeFrame: 4
        case .confetti: 4.2
        }
    }
}

public struct EffectsSettings: Codable, Hashable, Sendable {
    public static let strengths = 0.3...1.5

    /// How hard the picture moves. 1 is as designed.
    public var strength = 1.0
    /// Sound volume, 0 to 1.
    public var volume = 0.7
    public var soundsOn = true
    /// Written on the freeze frame's photo. Empty for none.
    public var freezeCaption = "It worked on my machine"

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EffectsSettings()
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? d.strength
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? d.volume
        soundsOn = try c.decodeIfPresent(Bool.self, forKey: .soundsOn) ?? d.soundsOn
        freezeCaption = try c.decodeIfPresent(String.self, forKey: .freezeCaption) ?? d.freezeCaption
    }

    /// The gain sounds play at. Squared, so the slider sounds even.
    public var gain: Float { soundsOn ? Float(volume * volume) : 0 }
}

/// Repeatable random numbers: a seed always gives the same sequence.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(_ seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var x = state
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }
}

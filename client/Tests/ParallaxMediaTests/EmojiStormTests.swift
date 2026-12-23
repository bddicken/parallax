import CoreImage
import Foundation
import ParallaxCore
import Testing
@testable import ParallaxMedia

@Suite struct EmojiStormTests {
    private let aspect = 16.0 / 9

    @Test func fliesUpFromBelowThenBurstsAndEnds() throws {
        let storm = EmojiStorm(emoji: ["🔥"], start: 10, seed: 1)
        #expect(storm.sprites(at: 10, aspect: aspect).isEmpty)
        let first = try #require(storm.sprites(at: 10.01, aspect: aspect).first)
        #expect(first.y + first.size / 2 < 0.1, "starts off the bottom")
        // All 20 up at some point, then more pieces than emoji once they pop.
        let counts = stride(from: 10.0, to: 14, by: 0.02).map { storm.sprites(at: $0, aspect: aspect).count }
        #expect(counts.max()! > EmojiStorm.count * 2)
        #expect(storm.sprites(at: 10.95, aspect: aspect).count >= EmojiStorm.count)
        #expect(!storm.isOver(at: 13))
        #expect(storm.isOver(at: 10 + EmojiStorm.seconds + 0.001))
        #expect(storm.sprites(at: 10 + EmojiStorm.seconds + 0.001, aspect: aspect).isEmpty, "nothing vanishes early")
    }

    @Test func staysAroundTheCanvas() {
        let storm = EmojiStorm(emoji: ["🔥"], start: 0, seed: 3)
        for time in stride(from: 0.02, to: EmojiStorm.seconds, by: 1 / 60) {
            let sprites = storm.sprites(at: time, aspect: aspect)
            #expect(sprites.allSatisfy { (0...1).contains($0.alpha) && $0.size > 0 && abs($0.x) < aspect * 0.65 })
        }
    }

    @Test func sharesTheStormBetweenDifferentEmoji() {
        let storm = EmojiStorm(emoji: ["🚀", "🎉"], start: 0, seed: 2)
        let sprites = storm.sprites(at: 0.95, aspect: aspect)
        #expect(Set(sprites.map(\.emoji)) == [0, 1])
    }

    @Test func drawsOnlyDuringAStorm() async throws {
        let node = EmojiStormNode(size: CGSize(width: 1920, height: 1080), fps: 60)
        #expect(node.image(at: 5) == nil)
        node.storm(["🔥"], at: 5)
        var image: CIImage?
        for _ in 0..<100 where image == nil {
            image = node.image(at: 6)
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(image?.extent == CGRect(x: 0, y: 0, width: 1920, height: 1080), "the whole canvas, so it isn't stretched")
        #expect(node.image(at: 5 + EmojiStorm.seconds + 0.001) == nil)
    }

    @Test func aBusyChatCantPileUpStorms() {
        let node = EmojiStormNode(size: CGSize(width: 1920, height: 1080), fps: 60)
        let started = (0..<20).count { _ in node.storm(["🔥"], at: 1) }
        #expect(started == EmojiStormNode.maxStorms)
        #expect(node.storm(["🔥"], at: 1 + EmojiStorm.seconds + 0.001))
        #expect(!node.storm([], at: 100))
    }

    /// 4K canvases get a 1080p storm, scaled up by the compositor.
    @Test func drawsAtMost1080High() throws {
        let node = EmojiStormNode(size: CGSize(width: 3840, height: 2160), fps: 60)
        let storms = (0..<EmojiStormNode.maxStorms).map { EmojiStorm(emoji: ["🔥", "🚀"], start: 0, seed: UInt64($0)) }
        #expect(node.draw(storms, at: 1)?.extent.size == CGSize(width: 1920, height: 1080))
        if ProcessInfo.processInfo.environment["PARALLAX_CHAT_PREVIEW"] != nil {
            let clock = ContinuousClock()
            let worst = stride(from: 0.5, to: 3, by: 0.05).map { t in clock.measure { _ = node.draw(storms, at: t) } }.max()!
            print("slowest frame of \(storms.count) storms: \(worst)")
        }
    }
}

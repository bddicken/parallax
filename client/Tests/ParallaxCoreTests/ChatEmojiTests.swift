import Testing
@testable import ParallaxCore

@Suite struct ChatEmojiTests {
    @Test func findsEachEmojiOnce() {
        #expect(ChatEmoji.all(in: "🔥🔥🔥 let's go 🚀") == ["🔥", "🚀"])
        #expect(ChatEmoji.all(in: "🔥🚀🎉😂👋") == ["🔥", "🚀", "🎉"], "at most three")
    }

    @Test func keepsCombinedEmojiWhole() {
        #expect(ChatEmoji.all(in: "👩‍💻 👍🏽 🇧🇷 1️⃣") == ["👩‍💻", "👍🏽", "🇧🇷"])
        #expect(ChatEmoji.all(in: "1️⃣") == ["1️⃣"])
        #expect(ChatEmoji.all(in: "❤️") == ["❤️"])
        #expect(ChatEmoji.all(in: "\u{2764}") == ["\u{2764}"])
    }

    @Test func ignoresPlainText() {
        #expect(ChatEmoji.all(in: "O(log n) is #1, 100% © 2026 ™ :) * 42").isEmpty)
        #expect(ChatEmoji.all(in: "").isEmpty)
    }
}

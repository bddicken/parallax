import CoreImage
import Foundation
import ImageIO
import ParallaxCore
import Testing
import UniformTypeIdentifiers
@testable import ParallaxMedia

@MainActor
@Suite struct ChatOverlayTests {
    private let lines = [
        ChatOverlayLine(author: "alice", text: "First!", logo: .twitch),
        ChatOverlayLine(author: "bob", text: "This one is long enough that it wraps onto a second line in the feed.", logo: .x),
        ChatOverlayLine(author: "carol", text: "hi from YouTube 🔥", logo: .youtube),
    ]

    /// All messages share one box that fills the feed's frame: down its
    /// right edge (clear of text) the background is unbroken from bottom to
    /// top, and the messages sit at the bottom.
    @Test func messagesShareOneBoxTheSizeOfTheFeed() throws {
        let size = CGSize(width: 500, height: 990)
        let image = try render(ChatOverlayRenderer.feed(lines, size: size), size: size)
        let x = Int(size.width) - 4
        // Skip the rounded corners at the top and bottom.
        #expect((16..<(Int(size.height) - 16)).allSatisfy { (140...170).contains(alpha(image, x: x, y: $0)) },
                "one semi-transparent box, no gaps")
        // Text (opaque) near the bottom, none near the top.
        let opaque = { (y: Int) in (0..<Int(size.width)).contains { alpha(image, x: $0, y: y) == 255 } }
        #expect((Int(size.height) - 200..<Int(size.height)).contains { opaque($0) })
        #expect(!(0..<200).contains { opaque($0) })
    }

    @Test func showsTheBoxBeforeAnyChat() throws {
        let size = CGSize(width: 500, height: 990)
        let image = try render(ChatOverlayRenderer.feed([], size: size), size: size)
        #expect(stride(from: 20, to: Int(size.height) - 20, by: 10).allSatisfy { (140...170).contains(alpha(image, x: 250, y: $0)) })
    }

    private func chatter(_ count: Int) -> [ChatOverlayLine] {
        let said = ["great stream!", "what's the latency like on this setup? asking for a friend with a very old laptop", "shipped it 🚀🎉",
                    "can you zoom in?", "B-trees 😍", "Swift or Rust for the server?"]
        let logos: [PlatformLogo] = [.youtube, .x, .twitch]
        return (0..<count).map { ChatOverlayLine(id: "\($0)", author: "viewer_\($0)", text: said[$0 % said.count], logo: logos[$0 % 3]) }
    }

    /// A new message slides in: the first frame is the feed as it was
    /// before it arrived, the last is the feed with it, and in between the
    /// others are partway up.
    @Test func newMessageSlidesIn() throws {
        let size = CGSize(width: 500, height: 300)
        let many = chatter(20)
        let layers = ChatOverlayRenderer.feedLayers(many, arriving: 1, size: size)
        #expect(layers.shift > 20)

        let before = try render(ChatOverlayRenderer.feed(Array(many.dropLast()), size: size), size: size)
        let after = try render(ChatOverlayRenderer.feed(many, size: size), size: size)
        let node = ChatFeedNode(ChatOverlayRenderer.feedLayers(Array(many.dropLast()), arriving: 0, size: size))
        node.show(layers, animated: true, at: 100)
        func shown(_ time: Double) throws -> CGImage { try render(try #require(node.image(at: time)), size: size) }
        #expect(differing(try shown(100), before) < 0.002)
        #expect(differing(try shown(100 + ChatFeedNode.slideSeconds), after) < 0.002)
        let middle = try shown(100.1)
        #expect(differing(middle, before) > 0.01 && differing(middle, after) > 0.01)
    }

    /// Another message in the middle of a slide picks up from there.
    @Test func messagesMidSlideDontJump() throws {
        let size = CGSize(width: 500, height: 300)
        let many = chatter(20)
        let node = ChatFeedNode(ChatOverlayRenderer.feedLayers(Array(many.dropLast(2)), arriving: 0, size: size))
        node.show(ChatOverlayRenderer.feedLayers(Array(many.dropLast()), arriving: 1, size: size), animated: true, at: 100)
        let before = try render(try #require(node.image(at: 100.1)), size: size)
        node.show(ChatOverlayRenderer.feedLayers(many, arriving: 1, size: size), animated: true, at: 100.1)
        #expect(differing(try render(try #require(node.image(at: 100.1)), size: size), before) < 0.002)
    }

    /// Messages that don't fit fade out toward the top, never cut off.
    @Test func fadesOutAtTheTop() throws {
        let size = CGSize(width: 500, height: 600)
        let image = try render(ChatOverlayRenderer.feed(chatter(60), size: size), size: size)
        let brightest = { (rows: Range<Int>) in
            let data = pixels(image)
            return rows.flatMap { y in (0..<image.width).map { Int(data[(y * image.width + $0) * 4 + 1]) } }.max() ?? 0
        }
        #expect(brightest(0..<4) < 10, "nothing at the very top")
        let upper = brightest(15..<45), middle = brightest(250..<350)
        #expect(upper > 10 && upper < 200, "partly faded near it")
        #expect(middle > 240, "solid below")
    }

    @Test func aFloodOfMessagesSlidesInAtMostOneBoxful() {
        let size = CGSize(width: 500, height: 300)
        #expect(ChatOverlayRenderer.feedLayers(chatter(30), arriving: 30, size: size).shift == size.height)
    }

    /// Rows are close together: a dozen one-line messages in under 400 px.
    @Test func rowsAreCompact() {
        let lines = (0..<12).map { ChatOverlayLine(author: "u\($0)", text: "hi 🔥", logo: .x) }
        let shift = ChatOverlayRenderer.feedLayers(lines, arriving: 12).shift
        #expect(shift / 12 < 33)
    }

    @Test func nameColorsStayTheSame() {
        #expect(ChatOverlayRenderer.nameColor("alice") == ChatOverlayRenderer.nameColor("alice"))
        #expect(Set((0..<50).map { ChatOverlayRenderer.nameColor("viewer_\($0)") }).count > 5)
    }

    nonisolated static let boxes = [CGSize(width: 1728, height: 216), CGSize(width: 420, height: 800), CGSize(width: 600, height: 600),
                        CGSize(width: 260, height: 90), CGSize(width: 3456, height: 432)]

    /// The card fills its box, and all of the message is on it, in text as
    /// big as fits.
    @Test(arguments: boxes) func featuredCardFillsItsBox(_ size: CGSize) throws {
        func image(_ text: String) throws -> CGImage {
            let line = ChatOverlayLine(author: "alice", text: text, logo: .x)
            let card = ChatOverlayRenderer.banner(line, size: size, scale: size.width > 3000 ? 2 : 1)
            #expect(card.extent.size == size)
            return try render(card, size: size)
        }
        /// Rows and columns with white text in them.
        func text(_ image: CGImage) -> (rows: [Int], columns: [Int]) {
            let data = pixels(image)
            var rows = Set<Int>(), columns = Set<Int>()
            for y in 0..<image.height { for x in 0..<image.width where data[(y * image.width + x) * 4] > 250 && data[(y * image.width + x) * 4 + 2] > 250 {
                rows.insert(y); columns.insert(x)
            } }
            return (rows.sorted(), columns.sorted())
        }
        let short = try image("great stream!"), long = try image("what's the latency like on this setup? asking for a friend")
        for y in [size.height * 0.5, size.height * 0.25] {
            #expect(alpha(short, x: 3, y: Int(y)) > 200 && alpha(short, x: Int(size.width) - 4, y: Int(y)) > 200, "edge to edge")
        }
        for shown in [text(short), text(long)] {
            let rows = try #require(shown.rows.last), columns = try #require(shown.columns.last)
            #expect(shown.rows[0] > 4 && rows < Int(size.height) - 4 && shown.columns[0] > 4 && columns < Int(size.width) - 4, "clear of the edges")
        }
    }

    @Test func featuredTextGrowsWithTheBox() throws {
        func ink(_ size: CGSize) throws -> Int {
            let data = pixels(try render(ChatOverlayRenderer.banner(lines[1], size: size), size: size))
            return stride(from: 0, to: data.count, by: 4).count { data[$0] > 250 && data[$0 + 2] > 250 }
        }
        #expect(try ink(CGSize(width: 1200, height: 600)) > 3 * ink(CGSize(width: 600, height: 300)))
    }

    @Test func featuredMessageRisesInAndFadesOut() throws {
        let size = ChatOverlayRenderer.bannerSize
        let card = ChatOverlayRenderer.banner(lines[0])
        let node = FeaturedChatNode(image: nil)
        #expect(node.image(at: 0) == nil)
        node.show(card, animated: true, at: 10)
        let rising = try #require(node.image(at: 10.1))
        #expect(rising.extent.size == size, "full size all along, so it doesn't jump")
        #expect(differing(try render(rising, size: size), try render(card, size: size)) > 0.02)
        #expect(differing(try render(try #require(node.image(at: 11)), size: size), try render(card, size: size)) == 0)
        node.show(nil, animated: true, at: 20)
        #expect(node.image(at: 20.1)?.extent.size == size)
        #expect(node.image(at: 21) == nil)
    }

    /// Frames to look at: PARALLAX_CHAT_PREVIEW=<folder>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PARALLAX_CHAT_PREVIEW"] != nil))
    func savesPreviews() throws {
        let folder = try #require(ProcessInfo.processInfo.environment["PARALLAX_CHAT_PREVIEW"])
        let size = CGSize(width: 500, height: 700)
        try save(try render(ChatOverlayRenderer.feed(chatter(5), size: size), size: size), to: "\(folder)/feed-few.png")
        let node = ChatFeedNode(ChatOverlayRenderer.feedLayers(chatter(29), arriving: 0, size: size))
        node.show(ChatOverlayRenderer.feedLayers(chatter(30), arriving: 1, size: size), animated: true, at: 0)
        for (name, time) in [("start", 0.0), ("middle", 0.1), ("end", 1.0)] {
            try save(try render(try #require(node.image(at: time)), size: size), to: "\(folder)/feed-\(name).png")
        }
        for (name, text) in [("short", "great stream! 🔥"), ("long", String(repeating: "What happens to a B-tree when every insert is random? ", count: 5))] {
            let line = ChatOverlayLine(author: "Grace Hopper", text: text, logo: name == "short" ? .youtube : .twitch)
            for size in Self.boxes.dropLast() {
                try save(try render(ChatOverlayRenderer.banner(line, size: size), size: size), to: "\(folder)/card-\(name)-\(Int(size.width))x\(Int(size.height)).png")
            }
        }
        let canvas = CGSize(width: 1920, height: 1080)
        let storm = EmojiStorm(emoji: ["🔥"], start: 0, seed: 7), mixed = EmojiStorm(emoji: ["🚀", "🎉", "❤"], start: 0, seed: 8)
        let stormNode = EmojiStormNode(size: canvas, fps: 60)
        for time in [0.5, 1.2, 1.8, 2.4] {
            try save(try render(try #require(stormNode.draw([time == 1.8 ? mixed : storm], at: time)), size: canvas), to: "\(folder)/storm-\(time).png")
        }
    }

    /// Seven seconds of a scene with chat, a featured message, and storms,
    /// recorded the way a stream is: PARALLAX_CHAT_PREVIEW=<folder>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PARALLAX_CHAT_PREVIEW"] != nil))
    func recordsADemo() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["PARALLAX_CHAT_PREVIEW"])
        var profile = Profile()
        let sources = [VideoSource(name: "Back", kind: .color(RGBAColor(red: 0.16, green: 0.26, blue: 0.36))),
                       VideoSource(name: "Chat", kind: .chatFeed), VideoSource(name: "Featured", kind: .featuredChat),
                       VideoSource(name: "Storm", kind: .emojiStorm)]
        profile.videoSources = sources
        let scene = StudioScene(name: "Main", items: [
            SceneItem(sourceID: sources[0].id, contentMode: .stretch),
            SceneItem(sourceID: sources[1].id, frame: NormalizedRect(x: 0.72, y: 0.04, width: 0.26, height: 0.6)),
            SceneItem(sourceID: sources[2].id, frame: NormalizedRect(x: 0.05, y: 0.74, width: 0.9, height: 0.2)),
            SceneItem(sourceID: sources[3].id),
        ])
        profile.scenes = [scene]
        profile.programSceneID = scene.id
        profile.output = OutputSettings(width: 1920, height: 1080, fps: 60)
        profile.recording.directoryPath = folder
        let engine = MediaEngine()
        engine.apply(profile)
        engine.setProgram(scene.id, transition: TransitionSettings(kind: .cut))
        let all = chatter(40)
        engine.updateChat(feed: Array(all.prefix(22)), featured: nil)
        try await Task.sleep(for: .seconds(1))
        let files = try engine.startRecording(profile.recording)
        for i in 0..<14 {
            let line = all[22 + i]
            engine.updateChat(feed: Array(all.prefix(23 + i).suffix(30)), featured: (5..<11).contains(i) ? all[25] : nil)
            let emoji = ChatEmoji.all(in: line.text)
            if !emoji.isEmpty { engine.stormEmoji(emoji) }
            try await Task.sleep(for: .milliseconds(500))
        }
        _ = try await engine.stopRecording()
        print("demo: \(files.map { $0.path(percentEncoded: false) })")
    }

    private func render(_ image: CIImage, size: CGSize) throws -> CGImage {
        try #require(CIContext().createCGImage(image, from: CGRect(origin: .zero, size: size)))
    }

    private func alpha(_ image: CGImage, x: Int, y: Int) -> Int {
        var data = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return Int(data[3])
    }

    /// The share of pixels that differ noticeably between two images.
    private func differing(_ a: CGImage, _ b: CGImage) -> Double {
        let (pa, pb) = (pixels(a), pixels(b))
        var count = 0
        for i in stride(from: 0, to: pa.count, by: 4) where (0..<4).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 24 }) {
            count += 1
        }
        return Double(count) / Double(pa.count / 4)
    }

    private func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    /// The feed over a mid-gray background, to look at.
    private func save(_ image: CGImage, to path: String) throws {
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.35, green: 0.45, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let dest = try #require(CGImageDestinationCreateWithURL(URL(filePath: path) as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
    }
}

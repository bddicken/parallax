import AppKit
import CoreImage
import CoreMedia
import Foundation
import Metal
import ParallaxCore
import simd
import Testing
@testable import ParallaxMedia

@Suite struct StageEffectsTests {
    /// Small, so checking every pixel doesn't starve tests that keep time.
    private let canvas = CGRect(x: 0, y: 0, width: 160, height: 90)
    /// Set up like the compositor's.
    private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    /// Keeps the last frame and any sound above silence.
    private final class Capture: MediaSink, @unchecked Sendable {
        private let lock = NSLock()
        private var frame: CVPixelBuffer?
        private var samples: [Float] = []
        var last: CVPixelBuffer? { lock.withLock { frame } }
        var audio: [Float] { lock.withLock { samples } }
        func appendVideo(_ pixelBuffer: CVPixelBuffer, pts: CMTime) { lock.withLock { frame = pixelBuffer } }
        func appendAudio(_ buffer: UnsafeBufferPointer<Float>, frameCount: Int, pts: CMTime) { lock.withLock { samples += buffer } }
    }

    // MARK: Timing

    @Test func effectsEndByThemselves() throws {
        let effects = StageEffects()
        #expect(effects.frame(at: 0) == nil)
        for effect in StreamEffect.allCases {
            effects.start(effect, strength: 1, at: 10)
            #expect(effects.frame(at: 10.1)?.playing[effect] != nil)
            #expect(effects.frame(at: 10 + effect.seconds - 0.01)?.playing[effect] != nil)
            #expect(effects.frame(at: 10 + effect.seconds + 0.01) == nil)
        }
    }

    @Test func stopEndsEverythingAtOnce() {
        let effects = StageEffects()
        for effect in StreamEffect.allCases { effects.start(effect, strength: 1, at: 10) }
        effects.stop()
        #expect(effects.frame(at: 10.1) == nil)
    }

    // MARK: Pictures

    /// Every frame of every effect covers the canvas: no black edges from
    /// shaking, and nothing outside it.
    @Test(arguments: StreamEffect.allCases) func alwaysFillsTheCanvas(_ effect: StreamEffect) throws {
        let scene = CIImage(color: .green).cropped(to: canvas)
        for strength in [EffectsSettings.strengths.lowerBound, EffectsSettings.strengths.upperBound] {
            let effects = StageEffects()
            effects.start(effect, strength: strength, focus: .init(center: CGPoint(x: 0.95, y: 0.95), faceHeight: 0.1), at: 0, seed: 4)
            for time in stride(from: 0.01, to: effect.seconds, by: 0.1) {
                let image = try #require(effects.frame(at: time)).apply(to: scene, canvas: canvas, photo: scene)
                #expect(image.extent == canvas)
                let pixels = pixels(image)
                #expect(stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 }, "see-through at \(time)")
                if effect == .shake || effect == .punchIn || effect == .glitch {
                    #expect(stride(from: 1, to: pixels.count, by: 4).allSatisfy { pixels[$0] > 200 }, "a dark edge at \(time)")
                }
            }
        }
    }

    @Test func effectsStartAndEndOnThePlainPicture() throws {
        let scene = checkers()
        let plain = pixels(scene)
        for effect in [StreamEffect.shake, .punchIn, .dramatic, .freezeFrame] {
            let effects = StageEffects()
            effects.start(effect, strength: 1, at: 0, seed: 1)
            let end = pixels(try #require(effects.frame(at: effect.seconds - 0.001)).apply(to: scene, canvas: canvas, photo: scene))
            #expect(difference(plain, end) < 3, "\(effect) jumps at the end")
        }
    }

    /// Flashing is what harms people with photosensitive epilepsy, so the
    /// glitch may move things but not change how bright the picture is.
    @Test func glitchDoesntFlash() throws {
        let scene = checkers()
        let plain = brightness(pixels(scene))
        let effects = StageEffects()
        effects.start(.glitch, strength: 1.5, at: 0, seed: 9)
        for time in stride(from: 0.01, to: 0.6, by: 0.03) {
            let image = try #require(effects.frame(at: time)).apply(to: scene, canvas: canvas, photo: nil)
            #expect(abs(brightness(pixels(image)) - plain) < 14)
        }
    }

    @Test func zoomsTowardTheFocusWithoutLeavingThePicture() {
        let corner = CGPoint(x: 0.9, y: 0.8)
        let whole = EffectFrame.view(scale: 1, full: 3, focus: corner, canvas: canvas)
        #expect(whole == canvas)
        let close = EffectFrame.view(scale: 3, full: 3, focus: corner, canvas: canvas)
        #expect(canvas.insetBy(dx: -0.01, dy: -0.01).contains(close))
        #expect(close.contains(CGPoint(x: 0.9 * 160, y: 0.2 * 90)), "bottom right, in Core Image's bottom-up coordinates")
    }

    @Test func picksYourFaceNotOneOnYourScreen() {
        let camera = CGRect(x: 0.7, y: 0.6, width: 0.3, height: 0.4)
        let you = CGRect(x: 0.8, y: 0.7, width: 0.06, height: 0.12), video = CGRect(x: 0.2, y: 0.2, width: 0.2, height: 0.4)
        #expect(FaceFinder.pick([video, you], cameras: [camera], fallback: camera).faceHeight == 0.12)
        // Looking away: still goes to the camera.
        let guess = FaceFinder.pick([video], cameras: [camera], fallback: camera)
        #expect(camera.contains(guess.center) && guess.faceHeight > 0)
        #expect(FaceFinder.focus(in: nil, cameras: []) == StageEffects.Focus())
    }

    @Test func confettiCrossesTheCanvasAndFades() {
        let confetti = Confetti(seed: 2), aspect = 16.0 / 9
        #expect(confetti.pieces(at: 0, aspect: aspect).isEmpty)
        let up = confetti.pieces(at: 0.8, aspect: aspect)
        #expect(up.count > 300)
        #expect(up.contains { abs($0.center.x) < 0.2 } && up.contains { $0.center.y > 0.6 })
        #expect(up.count { $0.center.x < 0 } > 100 && up.count { $0.center.x > 0 } > 100)
        // It's thrown fast, and drifts down slowly.
        func speed(_ pieces: [Confetti.Piece]) -> Double { pieces.reduce(0) { $0 + simd_length($1.smear) } / Double(pieces.count) }
        #expect(speed(confetti.pieces(at: 0.12, aspect: aspect)) > speed(confetti.pieces(at: 2, aspect: aspect)) * 6)
        let end = StreamEffect.confetti.seconds
        #expect(confetti.pieces(at: end - 0.01, aspect: aspect).allSatisfy { $0.alpha < 0.05 })
        #expect(confetti.pieces(at: end, aspect: aspect).isEmpty)
        // Fits a tall canvas too.
        let tall = confetti.pieces(at: 0.8, aspect: 9.0 / 16)
        #expect(tall.count > 250 && tall.contains { abs($0.center.x) < 0.1 })
    }

    // MARK: In the pipeline

    @Test func effectsReachTheStreamButNotChatOrSceneFiles() async throws {
        let registry = SourceRegistry(), sinks = SinkHub()
        let back = UUID(), chat = UUID()
        registry[back] = StaticImageNode(image: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)))
        registry[chat] = StaticImageNode(image: CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64)))
        let scene = StudioScene(name: "Main", items: [
            SceneItem(sourceID: back, contentMode: .stretch),
            SceneItem(sourceID: chat, frame: LayoutPreset.rightHalf.rect, contentMode: .stretch),
        ])
        let program = Capture(), recording = Capture(), alone = Capture()
        sinks.add(program)
        sinks.add(recording, feed: .recording)
        sinks.add(alone, feed: .scene(scene.id))
        let compositor = Compositor(registry: registry, sinks: sinks)
        compositor.update(scenes: [scene], output: OutputSettings(width: 320, height: 180, fps: 30), steady: [chat])
        compositor.setProgram(scene.id, transition: TransitionSettings(kind: .cut))
        compositor.effects.start(.dramatic, strength: 1, at: hostNow() - 0.8)
        compositor.start()
        defer { compositor.stop() }
        try await Task.sleep(for: .milliseconds(300))
        for sink in [program, recording] {
            let p = try pixel(try #require(sink.last), x: 0.25, y: 0.5)
            #expect(abs(p.r - p.g) < 6 && abs(p.g - p.b) < 6, "black and white")
            #expect(try pixel(try #require(sink.last), x: 0.75, y: 0.5) == (0, 0, 255), "chat is left alone")
        }
        #expect(try pixel(try #require(alone.last), x: 0.25, y: 0.5) == (255, 0, 0))

        compositor.effects.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try pixel(try #require(program.last), x: 0.25, y: 0.5) == (255, 0, 0))
    }

    @Test func freezeFrameHoldsThePictureFromWhenItStarted() async throws {
        let registry = SourceRegistry(), sinks = SinkHub(), program = Capture()
        let back = UUID()
        func fill(_ color: CIColor) { registry[back] = StaticImageNode(image: CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))) }
        fill(.red)
        let scene = StudioScene(name: "Main", items: [SceneItem(sourceID: back, contentMode: .stretch)])
        sinks.add(program)
        let compositor = Compositor(registry: registry, sinks: sinks)
        compositor.update(scenes: [scene], output: OutputSettings(width: 320, height: 180, fps: 30))
        compositor.setProgram(scene.id, transition: TransitionSettings(kind: .cut))
        compositor.start()
        defer { compositor.stop() }
        compositor.effects.start(.freezeFrame, strength: 1)
        try await Task.sleep(for: .milliseconds(200))
        fill(.blue)
        try await Task.sleep(for: .milliseconds(500))
        let frame = try #require(program.last)
        #expect(try pixel(frame, x: 0.5, y: 0.5) == (255, 0, 0), "the photo")
        let edge = try pixel(frame, x: 0.01, y: 0.5)
        #expect(edge.b > 40 && edge.r < 40, "live behind it")
    }

    @Test func soundsReachEveryMixAndStopCleanly() {
        let sinks = SinkHub(), program = Capture(), recording = Capture(), monitor = Capture()
        sinks.add(program)
        sinks.add(recording, feed: .recording)
        let mixer = AudioMixer(sinks: sinks)
        mixer.setMonitor(monitor)
        mixer.setMonitorMix([UUID(): 0.5])  // its own mix
        mixer.effects.play([Float](repeating: 0.4, count: 48000), gain: 0.5)
        for _ in 0..<3 { mixer.mixChunk() }
        for sink in [program, recording, monitor] { #expect(sink.audio.suffix(100).allSatisfy { abs($0 - 0.2) < 0.001 }) }
        mixer.effects.stop()
        for _ in 0..<4 { mixer.mixChunk() }
        let audio = program.audio
        #expect(audio.suffix(960).allSatisfy { $0 == 0 })
        #expect(zip(audio.dropFirst(960), audio.dropFirst(962)).allSatisfy { abs($0 - $1) < 0.01 }, "fades, doesn't click")
    }

    @Test(arguments: StreamEffect.allCases) func everyEffectHasACleanSound(_ effect: StreamEffect) throws {
        let samples = EffectSoundPlayer.samples(for: effect)
        let seconds = Double(samples.count / 2) / 48000
        #expect((0.5...5).contains(seconds))
        #expect(samples.allSatisfy { $0.isFinite })
        #expect((0.4...0.95).contains(samples.map(abs).max() ?? 0), "loud enough, without clipping")
        // The loudest 100 ms: none lost, none overpowering. The bomb is the loudest.
        let blocks = stride(from: 0, to: samples.count - 9600, by: 2400).map { start in
            (samples[start..<start + 9600].reduce(0) { $0 + $1 * $1 } / 9600).squareRoot()
        }
        #expect((0.1...0.6).contains(blocks.max() ?? 0))
        #expect(abs(samples[0]) < 0.05 && abs(samples[samples.count - 1]) < 0.001, "no click at either end")
        let mean = samples.reduce(0, +) / Float(samples.count)
        #expect(abs(mean) < 0.02, "no DC offset")
        // Starts right away, in time with the picture.
        let first = try #require(samples.firstIndex { abs($0) > 0.1 })
        #expect(first / 2 < 48000 / 10)
    }

    @Test func theOrchestraHoldsItsLastNote() {
        let samples = EffectSoundPlayer.samples(for: .dramatic)
        func loudness(_ from: Double, _ to: Double) -> Float {
            let part = samples[Int(from * 48000) * 2..<Int(to * 48000) * 2]
            return (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
        }
        #expect(loudness(0.6, 0.9) > loudness(0, 0.3), "the third hit is the big one")
        #expect(loudness(1.8, 2.2) > 0.1, "held while the picture is")
        #expect(loudness(4, 4.3) < loudness(1.8, 2.2) / 10, "dies away")
    }

    // MARK: To look at and listen to

    /// Frames, sounds, and a recording: PARALLAX_EFFECTS_PREVIEW=<folder>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PARALLAX_EFFECTS_PREVIEW"] != nil))
    @MainActor func savesPreviews() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["PARALLAX_EFFECTS_PREVIEW"])
        for effect in StreamEffect.allCases {
            let samples = EffectSoundPlayer.samples(for: effect)
            try samples.withUnsafeBytes { Data($0) }.write(to: URL(filePath: "\(folder)/\(effect.rawValue).f32"))
        }
        let picture = "\(folder)/scene.png"
        let size = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let image = try #require(CIImage(contentsOf: URL(filePath: picture)))
        let buffer = try #require(self.buffer(image, size: size))
        let camera = CGRect(x: 0.7, y: 0.56, width: 0.28, height: 0.4)
        let focus = FaceFinder.focus(in: buffer, cameras: [camera])
        print("focus: \(focus), whole frame: \(FaceFinder.focus(in: buffer, cameras: [CGRect(x: 0, y: 0, width: 1, height: 1)]))")
        let caption = EffectFrame.captionImage("Ship it")
        for (effect, times) in [(StreamEffect.shake, [0.05, 0.15]), (.punchIn, [0.08, 0.8]), (.dramatic, [0.3, 1.5]), (.glitch, [0.03, 0.4]),
                                (.freezeFrame, [0.06, 2]), (.confetti, [0.05, 0.15, 0.5, 1.2, 2.5, 4])] {
            for time in times {
                let effects = StageEffects()
                effects.start(effect, strength: 1, focus: focus, caption: caption, at: 0, seed: 12)
                var out = try #require(effects.frame(at: time)).apply(to: image, canvas: size, photo: image)
                if effect == .confetti { out = try #require(Confetti(seed: 12).draw(at: time, size: size.size)).composited(over: out) }
                let png = try #require(context.pngRepresentation(of: out, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
                try png.write(to: URL(filePath: "\(folder)/\(effect.rawValue)-\(time).png"))
            }
        }

        var profile = Profile()
        let sources = [VideoSource(name: "Desk", kind: .image(path: picture)), VideoSource(name: "Chat", kind: .chatFeed)]
        profile.videoSources = sources
        let scene = StudioScene(name: "Main", items: [
            SceneItem(sourceID: sources[0].id, contentMode: .stretch),
            SceneItem(sourceID: sources[1].id, frame: NormalizedRect(x: 0.72, y: 0.04, width: 0.26, height: 0.45)),
        ])
        profile.scenes = [scene]
        profile.programSceneID = scene.id
        profile.output = OutputSettings(width: 1920, height: 1080, fps: 60)
        profile.recording.directoryPath = folder
        let engine = MediaEngine()
        engine.apply(profile)
        engine.setProgram(scene.id, transition: TransitionSettings(kind: .cut))
        engine.prepareEffects()
        engine.updateChat(feed: [ChatOverlayLine(author: "Grace Hopper", text: "ship it", logo: .youtube)], featured: nil)
        try await Task.sleep(for: .seconds(3))
        let files = try engine.startRecording(profile.recording)
        for effect in StreamEffect.allCases {
            try await Task.sleep(for: .milliseconds(500))
            engine.play(effect, settings: profile.effects)
            try await Task.sleep(for: .seconds(effect.seconds))
        }
        _ = try await engine.stopRecording()
        print("demo: \(files.map { $0.path(percentEncoded: false) })")
    }

    /// How long each effect takes to draw at 4K: PARALLAX_EFFECTS_TIMING=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PARALLAX_EFFECTS_TIMING"] != nil))
    func timesEffectsAt4K() throws {
        let size = CGRect(x: 0, y: 0, width: 3840, height: 2160)
        let gpu = CIContext(mtlDevice: try #require(MTLCreateSystemDefaultDevice()), options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        let scene = CIImage(cvPixelBuffer: try #require(buffer(checkers().transformed(by: CGAffineTransform(scaleX: 24, y: 24)), size: size)))
        let out = try #require(buffer(scene, size: size))
        func milliseconds(_ draw: (Double) throws -> CIImage) rethrows -> String {
            var times: [Double] = []
            for i in 0..<40 {
                let start = hostNow()
                gpu.render(try draw(0.02 + Double(i) * 0.013), to: out, bounds: size, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                CVPixelBufferLockBaseAddress(out, .readOnly)  // waits for the GPU
                CVPixelBufferUnlockBaseAddress(out, .readOnly)
                times.append((hostNow() - start) * 1000)
            }
            times = times.dropFirst(5).sorted()
            return String(format: "median %.1f ms, slowest %.1f ms", times[times.count / 2], times.last!)
        }
        print("4K plain: \(milliseconds { _ in scene })")
        for effect in StreamEffect.allCases where effect != .confetti {
            let effects = StageEffects()
            effects.start(effect, strength: 1, at: 0, seed: 3)
            print("4K \(effect.rawValue): \(try milliseconds { try #require(effects.frame(at: $0)).apply(to: scene, canvas: size, photo: scene) })")
        }
        let effects = StageEffects()
        for effect in StreamEffect.allCases { effects.start(effect, strength: 1, at: 0, seed: 3) }
        print("4K all at once: \(try milliseconds { try #require(effects.frame(at: $0)).apply(to: scene, canvas: size, photo: scene) })")
        let confetti = Confetti(seed: 1)
        let start = hostNow()
        for i in 0..<20 { _ = confetti.draw(at: 0.3 + Double(i) * 0.1, size: CGSize(width: 1920, height: 1080)) }
        print(String(format: "confetti, on its own queue: %.1f ms", (hostNow() - start) * 50))
    }

    // MARK: Helpers

    private func checkers() -> CIImage {
        CIImage(color: CIColor(red: 0.8, green: 0.5, blue: 0.2)).applyingFilter("CISourceOverCompositing", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty()]).cropped(to: canvas)
            .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: CIFilter(name: "CICheckerboardGenerator", parameters: [
                "inputWidth": 10, "inputColor0": CIColor.white, "inputColor1": CIColor(red: 0.3, green: 0.3, blue: 0.3)])!.outputImage!.cropped(to: canvas)])
    }

    private func pixels(_ image: CIImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: Int(canvas.width * canvas.height) * 4)
        context.render(image, toBitmap: &data, rowBytes: Int(canvas.width) * 4, bounds: canvas, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return data
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    private func brightness(_ p: [UInt8]) -> Double {
        Double(stride(from: 0, to: p.count, by: 4).reduce(0) { $0 + Int(p[$1]) + Int(p[$1 + 1]) + Int(p[$1 + 2]) }) / Double(p.count / 4 * 3)
    }

    private func buffer(_ image: CIImage, size: CGRect) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        if let buffer { context.render(image, to: buffer, bounds: size, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) }
        return buffer
    }

    private func pixel(_ buffer: CVPixelBuffer, x: Double, y: Double) throws -> (r: Int, g: Int, b: Int) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let p = base + Int(y * Double(CVPixelBufferGetHeight(buffer))) * CVPixelBufferGetBytesPerRow(buffer) + Int(x * Double(CVPixelBufferGetWidth(buffer))) * 4
        return (Int(p[2]), Int(p[1]), Int(p[0]))  // BGRA
    }
}

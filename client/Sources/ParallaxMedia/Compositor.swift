import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import CoreVideo
import Foundation
import Metal
import ParallaxCore

/// Renders the program scene at the output frame rate and hands each frame to
/// the sinks (preview, recorder, uplink). The recorder gets a second render
/// without the sources left out of the recording, but only while one of them
/// is on screen; otherwise it shares the program frame. Scenes recorded to
/// their own files are rendered in the same tick, with the same timestamp.
final class Compositor: @unchecked Sendable {
    private struct Transition {
        var from: UUID?
        var to: UUID
        var start: Double
        var duration: Double
    }

    let effects = StageEffects()
    private let registry: SourceRegistry
    private let sinks: SinkHub
    private let queue = DispatchQueue(label: "parallax.compositor", qos: .userInteractive)
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private let lock = NSLock()
    private var scenes: [UUID: StudioScene] = [:]
    private var program: UUID?
    private var transition: Transition?
    private var output = OutputSettings()
    /// Sources drawn in the program but not the recording.
    private var notRecorded: Set<UUID> = []
    /// Chat overlays, which effects leave alone when they're on top.
    private var steady: Set<UUID> = []
    private var lastFrame: CVPixelBuffer?

    // Only touched on `queue`.
    private var timer: DispatchSourceTimer?
    private var pool: CVPixelBufferPool?
    private var poolSize: (Int, Int)?
    private var timerFPS = 0
    /// The scene when the freeze frame started, with everything and (if it
    /// differs) as recorded. Kept until it's over.
    private var photos: [Bool: CIImage] = [:]
    private var photoSeed: UInt64?

    init(registry: SourceRegistry, sinks: SinkHub) {
        self.registry = registry
        self.sinks = sinks
        // Blend in sRGB (gamma) space like design tools and OBS do, so a 50%
        // shadow or a mid-fade looks 50% rather than washed out.
        let options: [CIContextOption: Any] = [
            .cacheIntermediates: false,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    var outputSettings: OutputSettings { lock.withLock { output } }

    /// The last program frame, to look for a face in.
    var latestFrame: CVPixelBuffer? { lock.withLock { lastFrame } }

    func update(scenes: [StudioScene], output: OutputSettings, notRecorded: Set<UUID> = [], steady: Set<UUID> = []) {
        lock.withLock {
            self.steady = steady
            self.scenes = Dictionary(uniqueKeysWithValues: scenes.map { ($0.id, $0) })
            self.output = output
            self.notRecorded = notRecorded
        }
        queue.async { [self] in
            if timer != nil, timerFPS != output.fps { startTimer() }
        }
    }

    func setProgram(_ id: UUID?, transition settings: TransitionSettings) {
        lock.withLock {
            let duration = Double(settings.durationMs) / 1000
            if settings.kind == .fade, duration > 0, program != nil, program != id, let id {
                transition = Transition(from: program, to: id, start: hostNow(), duration: duration)
            } else {
                transition = nil
            }
            program = id
        }
    }

    func start() {
        queue.async { [self] in startTimer() }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
        }
    }

    private func startTimer() {
        timer?.cancel()
        let fps = outputSettings.fps
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / fps), leeway: .microseconds(500))
        t.setEventHandler { [weak self] in self?.renderFrame() }
        t.resume()
        timer = t
        timerFPS = fps
    }

    private func renderFrame() {
        let now = hostNow()
        let fx = effects.frame(at: now)
        if photoSeed != fx?.playing[.freezeFrame]?.seed {
            photoSeed = fx?.playing[.freezeFrame]?.seed
            photos = [:]
        }
        let (scenes, program, transition, output, notRecorded) = lock.withLock {
            () -> ([UUID: StudioScene], UUID?, Transition?, OutputSettings, Set<UUID>) in
            if let t = self.transition, now - t.start >= t.duration { self.transition = nil }
            return (self.scenes, self.program, self.transition, self.output, self.notRecorded)
        }
        let canvas = CGRect(x: 0, y: 0, width: output.width, height: output.height)
        let pts = CMTime(hostSeconds: now)
        let feeds = sinks.byFeed
        let programSinks = feeds.program, recordingSinks = feeds.recording
        let showing = [program, transition?.from].compactMap { $0.flatMap { scenes[$0] } }
        let leftOutShowing = showing.contains { scene in
            scene.items.contains { $0.isVisible && notRecorded.contains($0.sourceID) }
        }
        let recordingDiffers = !recordingSinks.isEmpty && leftOutShowing

        let image = composite(scenes, program: program, transition: transition, time: now, canvas: canvas, leavingOut: [], effects: fx)
        guard let buffer = makeBuffer(width: output.width, height: output.height) else { return }
        context.render(image, to: buffer, bounds: canvas, colorSpace: colorSpace)
        lock.withLock { lastFrame = buffer }
        for sink in programSinks { sink.appendVideo(buffer, pts: pts) }

        var recordingBuffer = buffer
        if recordingDiffers {
            let image = composite(scenes, program: program, transition: transition, time: now, canvas: canvas,
                                  leavingOut: notRecorded, effects: fx)
            guard let buffer = makeBuffer(width: output.width, height: output.height) else { return }
            context.render(image, to: buffer, bounds: canvas, colorSpace: colorSpace)
            recordingBuffer = buffer
        }
        for sink in recordingSinks { sink.appendVideo(recordingBuffer, pts: pts) }

        // Scenes recorded on their own, with the same timestamp, so files
        // recorded together line up frame for frame. They're for editing
        // later, so they never get effects. The live scene without a fade or
        // effects is the recording frame already.
        for (id, outputs) in feeds.scenes {
            var frame = recordingBuffer
            if id != program || transition != nil || fx != nil || (leftOutShowing && !recordingDiffers) {
                let image = render(scenes[id], time: now, canvas: canvas, leavingOut: notRecorded)
                guard let buffer = makeBuffer(width: output.width, height: output.height) else { continue }
                context.render(image, to: buffer, bounds: canvas, colorSpace: colorSpace)
                frame = buffer
            }
            for sink in outputs { sink.appendVideo(frame, pts: pts) }
        }
    }

    /// Returns once any frame being rendered has been handed to the sinks.
    func flush() async {
        await withCheckedContinuation { cont in queue.async { cont.resume() } }
    }

    /// The program scene, mid-fade if a transition is running, without the
    /// sources in `leavingOut`.
    private func composite(_ scenes: [UUID: StudioScene], program: UUID?, transition: Transition?, time: Double,
                           canvas: CGRect, leavingOut: Set<UUID>, effects fx: EffectFrame?) -> CIImage {
        let image = compositeScenes(scenes, program: program, transition: transition, time: time, canvas: canvas,
                                    leavingOut: leavingOut, effects: fx)
        guard let fx, let confetti = effects.confetti(fx, at: time, canvas: canvas) else { return image }
        return confetti.composited(over: image).cropped(to: canvas)
    }

    private func compositeScenes(_ scenes: [UUID: StudioScene], program: UUID?, transition: Transition?, time: Double,
                                 canvas: CGRect, leavingOut: Set<UUID>, effects fx: EffectFrame?) -> CIImage {
        let image = render(scenes[program ?? UUID()], time: time, canvas: canvas, leavingOut: leavingOut, effects: fx)
        guard let t = transition else { return image }
        let from = render(t.from.flatMap { scenes[$0] }, time: time, canvas: canvas, leavingOut: leavingOut, effects: fx)
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = from
        dissolve.targetImage = image
        dissolve.time = Float(min(1, max(0, (time - t.start) / t.duration)))
        return dissolve.outputImage ?? image
    }

    /// `scene` with `fx` on it, all but the chat overlays at the top.
    private func render(_ scene: StudioScene?, time: Double, canvas: CGRect, leavingOut: Set<UUID>, effects fx: EffectFrame? = nil) -> CIImage {
        var result = CIImage(color: .black).cropped(to: canvas)
        let items = (scene?.items ?? []).filter { $0.isVisible && !leavingOut.contains($0.sourceID) }
        let steady = lock.withLock { self.steady }
        let affected = (items.lastIndex { !steady.contains($0.sourceID) } ?? -1) + 1
        if affected == 0 { result = affect(result, fx, canvas: canvas, leavingOut: leavingOut) }
        for (i, item) in items.enumerated() {
            defer { if i == affected - 1 { result = affect(result, fx, canvas: canvas, leavingOut: leavingOut) } }
            guard let node = registry[item.sourceID], let source = node.image(at: time) else { continue }
            let extent = source.extent
            let frame = item.frame.denormalized(in: canvas.size)
            guard let p = Placement.compute(sourceSize: extent.size, crop: item.crop, frame: frame, mode: item.contentMode) else { continue }

            // Placement is top-left origin; Core Image is bottom-left.
            let src = CGRect(x: extent.minX + p.sourceRect.minX, y: extent.minY + extent.height - p.sourceRect.maxY,
                             width: p.sourceRect.width, height: p.sourceRect.height)
            let dst = CGRect(x: p.destRect.minX, y: canvas.height - p.destRect.maxY,
                             width: p.destRect.width, height: p.destRect.height)
            let transform = CGAffineTransform(translationX: -src.minX, y: -src.minY)
                .concatenating(CGAffineTransform(scaleX: dst.width / src.width, y: dst.height / src.height))
                .concatenating(CGAffineTransform(translationX: dst.minX, y: dst.minY))
            var placed = source
                .cropped(to: src)
                .clampedToExtent()
                .transformed(by: transform, highQualityDownsample: true)
                .cropped(to: dst)
            placed = styled(placed, in: dst, item: item, canvasHeight: canvas.height)
            // Blur or fog what's beneath, within the item's frame.
            if let effect = (node as? BackdropNode)?.backdrop {
                let beneath = effect.apply(to: result, in: dst, canvasHeight: canvas.height)
                result = rounded(beneath, in: dst, item: item).composited(over: result)
            }
            if let shadow = shadow(of: placed, item.shadow, canvasHeight: canvas.height) {
                result = shadow.composited(over: result)
            }
            result = placed.composited(over: result)
        }
        return result
    }

    private func affect(_ image: CIImage, _ fx: EffectFrame?, canvas: CGRect, leavingOut: Set<UUID>) -> CIImage {
        guard let fx, fx.changesScene else { return image }
        let whole = leavingOut.isEmpty
        if fx.playing[.freezeFrame] != nil, photos[whole] == nil,
           let buffer = makeBuffer(width: Int(canvas.width), height: Int(canvas.height)) {
            context.render(image, to: buffer, bounds: canvas, colorSpace: colorSpace)
            photos[whole] = CIImage(cvPixelBuffer: buffer)
        }
        return fx.apply(to: image, canvas: canvas, photo: photos[whole])
    }

    private func cornerRadius(of rect: CGRect, item: SceneItem) -> Float {
        Float(min(rect.width, rect.height) * min(0.5, max(0, item.cornerRadius)))
    }

    /// `image` with the item's rounded corners cut out.
    private func rounded(_ image: CIImage, in rect: CGRect, item: SceneItem) -> CIImage {
        let radius = cornerRadius(of: rect, item: item)
        guard radius > 0 else { return image }
        let mask = CIFilter.roundedRectangleGenerator()
        mask.extent = rect
        mask.radius = radius
        mask.color = .white
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = CIImage.empty()
        blend.maskImage = mask.outputImage
        return blend.outputImage ?? image
    }

    private func styled(_ image: CIImage, in rect: CGRect, item: SceneItem, canvasHeight: CGFloat) -> CIImage {
        let radius = cornerRadius(of: rect, item: item)
        var out = rounded(image, in: rect, item: item)
        if item.border.isEnabled, item.border.width > 0 {
            let width = Float(item.border.width * canvasHeight / 1080)
            // The generator strokes inward from the extent, so it hugs the image edge.
            let stroke = CIFilter.roundedRectangleStrokeGenerator()
            stroke.extent = rect
            stroke.radius = radius
            stroke.width = width
            let c = item.border.color
            stroke.color = CIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
            if let border = stroke.outputImage { out = border.composited(over: out) }
        }
        return out
    }

    /// A blurred, tinted copy of the item's alpha, so the shadow follows
    /// rounded corners and transparent overlays rather than the box.
    private func shadow(of image: CIImage, _ settings: ItemShadow, canvasHeight: CGFloat) -> CIImage? {
        guard settings.isEnabled, settings.opacity > 0 else { return nil }
        let c = settings.color
        let tint = CIFilter.colorMatrix()
        tint.inputImage = image
        tint.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        tint.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        tint.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        tint.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(settings.opacity * c.alpha))
        tint.biasVector = CIVector(x: c.red, y: c.green, z: c.blue, w: 0)
        guard var shadow = tint.outputImage else { return nil }
        let blur = settings.blur * canvasHeight / 1080
        if blur > 0.5 {
            let gaussian = CIFilter.gaussianBlur()
            gaussian.inputImage = shadow
            gaussian.radius = Float(blur)
            shadow = gaussian.outputImage ?? shadow
        }
        // Offset is top-left origin; Core Image's y axis points up.
        let offset = settings.offset(canvasHeight: canvasHeight)
        return shadow.transformed(by: CGAffineTransform(translationX: offset.width, y: -offset.height))
    }

    private func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if poolSize.map({ $0 != (width, height) }) ?? true {
            let attrs: [CFString: Any] = [
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 8] as CFDictionary, attrs as CFDictionary, &pool)
            poolSize = (width, height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        if let buffer {
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        return buffer
    }
}

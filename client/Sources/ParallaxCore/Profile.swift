import CoreGraphics
import Foundation

public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }
}

public enum VideoSourceKind: Codable, Hashable, Sendable {
    /// `name`/`modelID` let a camera be found again if macOS gives it a new
    /// uniqueID (e.g. plugged into a different port).
    case camera(uniqueID: String, name: String? = nil, modelID: String? = nil)
    /// `uuid` is the display's hardware identity, stable across restarts;
    /// `displayID` is only valid for the current login session.
    case display(displayID: UInt32, uuid: String? = nil, name: String? = nil)
    /// Window IDs change whenever the app relaunches, so the owning app and
    /// title are kept to find the window again.
    case window(windowID: UInt32, bundleID: String? = nil, title: String? = nil)
    case image(path: String)
    case color(RGBAColor)
    /// Rolling feed of recent chat messages.
    case chatFeed
    /// A single chat message the host has chosen to feature on screen.
    case featuredChat
    /// A "Stream starting soon" screen with a timer.
    case countdown(CountdownSettings)
    /// A "Starting soon" screen with no timer that blurs or fogs the scene beneath it.
    case startingSoon(StartingSoonSettings)
}

extension VideoSourceKind {
    /// Identifies the physical thing captured, ignoring descriptive metadata,
    /// so the same monitor or camera isn't added as two sources.
    public var deviceKey: String? {
        switch self {
        case .camera(let uniqueID, _, _): "camera:\(uniqueID)"
        case .display(let id, let uuid, _): "display:\(uuid ?? String(id))"
        case .window(let id, _, _): "window:\(id)"
        default: nil
        }
    }
}

extension VideoSourceKind {
    /// Sources saved by older builds have no device name in their kind; the
    /// source's own name (which defaults to the device name) stands in so the
    /// device can still be matched after its ID changes.
    public func withNameHint(_ sourceName: String) -> VideoSourceKind {
        switch self {
        case .camera(let uniqueID, nil, let modelID): .camera(uniqueID: uniqueID, name: sourceName, modelID: modelID)
        case .display(let id, nil, nil): .display(displayID: id, uuid: nil, name: sourceName)
        default: self
        }
    }
}

extension AudioSourceKind {
    public func withNameHint(_ sourceName: String) -> AudioSourceKind {
        switch self {
        case .device(let uniqueID, nil, let modelID): .device(uniqueID: uniqueID, name: sourceName, modelID: modelID)
        default: self
        }
    }

    public var deviceKey: String {
        switch self {
        case .device(let uniqueID, _, _): "device:\(uniqueID)"
        case .systemAudio: "system"
        case .music: "music"
        case .webPlayer: "webPlayer"
        }
    }
}

/// A video input. Sources are global; scenes place them via `SceneItem`s, so
/// one camera can appear in many scenes while being captured once.
public struct VideoSource: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: VideoSourceKind
    public var delayMs: Int
    /// False keeps it out of the local recording (e.g. chat overlays); the
    /// stream still shows it.
    public var isInRecording: Bool

    public init(id: UUID = UUID(), name: String, kind: VideoSourceKind, delayMs: Int = 0, isInRecording: Bool = true) {
        self.id = id
        self.name = name
        self.kind = kind
        self.delayMs = delayMs
        self.isInRecording = isInRecording
    }

    // Decodes profiles saved before newer fields existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(VideoSourceKind.self, forKey: .kind)
        delayMs = try c.decode(Int.self, forKey: .delayMs)
        isInRecording = try c.decodeIfPresent(Bool.self, forKey: .isInRecording) ?? true
    }
}

public struct ItemBorder: Codable, Hashable, Sendable {
    public var isEnabled = false
    /// Stroke width in pixels at 1080p; scaled with the canvas.
    public var width: Double = 6
    public var color = RGBAColor(red: 1, green: 1, blue: 1)

    public init(isEnabled: Bool = false, width: Double = 6, color: RGBAColor = RGBAColor(red: 1, green: 1, blue: 1)) {
        self.isEnabled = isEnabled
        self.width = width
        self.color = color
    }
}

public struct ItemShadow: Codable, Hashable, Sendable {
    public var isEnabled = false
    /// How far the shadow is offset, in pixels at 1080p.
    public var distance: Double = 12
    /// Direction the shadow falls, in degrees clockwise from right (90 = straight down).
    public var angle: Double = 90
    /// Blur radius in pixels at 1080p.
    public var blur: Double = 24
    public var opacity: Double = 0.5
    public var color = RGBAColor(red: 0, green: 0, blue: 0)

    public init(isEnabled: Bool = false, distance: Double = 12, angle: Double = 90, blur: Double = 24,
                opacity: Double = 0.5, color: RGBAColor = RGBAColor(red: 0, green: 0, blue: 0)) {
        self.isEnabled = isEnabled
        self.distance = distance
        self.angle = angle
        self.blur = blur
        self.opacity = opacity
        self.color = color
    }

    /// Offset in canvas pixels, top-left origin (+y is down).
    public func offset(canvasHeight: Double) -> CGSize {
        let scale = canvasHeight / 1080, radians = angle * .pi / 180
        return CGSize(width: cos(radians) * distance * scale, height: sin(radians) * distance * scale)
    }
}

public struct SceneItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var sourceID: UUID
    public var frame: NormalizedRect
    public var crop: CropInsets
    public var contentMode: ContentMode
    public var isVisible: Bool
    /// Fraction of the drawn image's shorter side; 0.5 makes a circle or pill.
    public var cornerRadius: Double
    public var border: ItemBorder
    public var shadow: ItemShadow

    public init(
        id: UUID = UUID(), sourceID: UUID, frame: NormalizedRect = .full,
        crop: CropInsets = .none, contentMode: ContentMode = .fit, isVisible: Bool = true,
        cornerRadius: Double = 0, border: ItemBorder = ItemBorder(), shadow: ItemShadow = ItemShadow()
    ) {
        self.id = id
        self.sourceID = sourceID
        self.frame = frame
        self.crop = crop
        self.contentMode = contentMode
        self.isVisible = isVisible
        self.cornerRadius = cornerRadius
        self.border = border
        self.shadow = shadow
    }

    // Decodes profiles saved before newer fields existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sourceID = try c.decode(UUID.self, forKey: .sourceID)
        frame = try c.decode(NormalizedRect.self, forKey: .frame)
        crop = try c.decodeIfPresent(CropInsets.self, forKey: .crop) ?? .none
        contentMode = try c.decodeIfPresent(ContentMode.self, forKey: .contentMode) ?? .fit
        isVisible = try c.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 0
        border = try c.decodeIfPresent(ItemBorder.self, forKey: .border) ?? ItemBorder()
        shadow = try c.decodeIfPresent(ItemShadow.self, forKey: .shadow) ?? ItemShadow()
    }
}

public struct StudioScene: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Drawn in order, so the last item is on top.
    public var items: [SceneItem]

    public init(id: UUID = UUID(), name: String, items: [SceneItem] = []) {
        self.id = id
        self.name = name
        self.items = items
    }
}

public enum AudioSourceKind: Codable, Hashable, Sendable {
    case device(uniqueID: String, name: String? = nil, modelID: String? = nil)
    /// Everything the Mac is playing, via ScreenCaptureKit (minus Parallax itself).
    case systemAudio
    /// Parallax's own music player, playing songs from the music library.
    case music
    /// Whatever plays in Parallax's built-in Suno window, captured straight
    /// from the web player.
    case webPlayer
}

/// Where music comes from.
public enum MusicMode: String, Codable, CaseIterable, Sendable {
    /// Songs downloaded into the music library, played by Parallax.
    case library
    /// Suno's own web player in Parallax's Suno window.
    case sunoPlayer
}

public enum ChannelMode: String, Codable, CaseIterable, Sendable {
    /// Take one input channel and place it center.
    case mono
    /// Take two consecutive input channels as left/right.
    case stereo
}

public struct NoiseGateSettings: Codable, Hashable, Sendable {
    public var isEnabled: Bool = false
    public var thresholdDB: Double = -45

    public init(isEnabled: Bool = false, thresholdDB: Double = -45) {
        self.isEnabled = isEnabled
        self.thresholdDB = thresholdDB
    }
}

/// Ten-band graphic EQ at the ISO octave centers.
public struct EQSettings: Codable, Hashable, Sendable {
    public static let frequencies: [Double] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    public static let gainRange: ClosedRange<Double> = -12...12

    public var isEnabled: Bool = false
    /// One gain per entry in `frequencies`.
    public var gainsDB: [Double] = Array(repeating: 0, count: EQSettings.frequencies.count)

    public init(isEnabled: Bool = false, gainsDB: [Double] = Array(repeating: 0, count: EQSettings.frequencies.count)) {
        self.isEnabled = isEnabled
        self.gainsDB = gainsDB
    }

    public var isFlat: Bool { gainsDB.allSatisfy { $0 == 0 } }

    /// Gain for band `i`, clamped to `gainRange`; 0 for a missing band.
    public func gain(band i: Int) -> Double {
        gainsDB.indices.contains(i) ? min(max(gainsDB[i], Self.gainRange.lowerBound), Self.gainRange.upperBound) : 0
    }
}

/// Turns an input down while you're talking into a microphone, e.g. music
/// under your voice.
public struct DuckSettings: Codable, Hashable, Sendable {
    public static let amountRange: ClosedRange<Double> = -30 ... -3

    public var isEnabled: Bool = false
    /// How far to turn it down while you talk.
    public var amountDB: Double = -12

    public init(isEnabled: Bool = false, amountDB: Double = -12) {
        self.isEnabled = isEnabled
        self.amountDB = amountDB
    }
}

public struct AudioSource: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: AudioSourceKind
    public var gainDB: Double
    public var isMuted: Bool
    public var delayMs: Int
    public var channelMode: ChannelMode
    /// Zero-based input channel (first of the pair for stereo).
    public var firstChannel: Int
    public var highPassEnabled: Bool
    public var gate: NoiseGateSettings
    public var eq: EQSettings
    public var duck: DuckSettings
    /// False keeps it out of the local recording (e.g. music); the stream
    /// still has it.
    public var isInRecording: Bool

    public init(
        id: UUID = UUID(), name: String, kind: AudioSourceKind, gainDB: Double = 0, isMuted: Bool = false,
        delayMs: Int = 0, channelMode: ChannelMode = .mono, firstChannel: Int = 0,
        highPassEnabled: Bool = false, gate: NoiseGateSettings = NoiseGateSettings(), eq: EQSettings = EQSettings(),
        duck: DuckSettings = DuckSettings(), isInRecording: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.gainDB = gainDB
        self.isMuted = isMuted
        self.delayMs = delayMs
        self.channelMode = channelMode
        self.firstChannel = firstChannel
        self.highPassEnabled = highPassEnabled
        self.gate = gate
        self.eq = eq
        self.duck = duck
        self.isInRecording = isInRecording
    }

    // Decodes profiles saved before newer fields existed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(AudioSourceKind.self, forKey: .kind)
        gainDB = try c.decode(Double.self, forKey: .gainDB)
        isMuted = try c.decode(Bool.self, forKey: .isMuted)
        delayMs = try c.decode(Int.self, forKey: .delayMs)
        channelMode = try c.decode(ChannelMode.self, forKey: .channelMode)
        firstChannel = try c.decode(Int.self, forKey: .firstChannel)
        highPassEnabled = try c.decode(Bool.self, forKey: .highPassEnabled)
        gate = try c.decode(NoiseGateSettings.self, forKey: .gate)
        eq = try c.decodeIfPresent(EQSettings.self, forKey: .eq) ?? EQSettings()
        duck = try c.decodeIfPresent(DuckSettings.self, forKey: .duck) ?? DuckSettings()
        isInRecording = try c.decodeIfPresent(Bool.self, forKey: .isInRecording) ?? true
    }
}

public struct OutputSettings: Codable, Hashable, Sendable {
    public var width: Int = 1920
    public var height: Int = 1080
    public var fps: Int = 30

    public init(width: Int = 1920, height: Int = 1080, fps: Int = 30) {
        self.width = width
        self.height = height
        self.fps = fps
    }
}

extension OutputSettings {
    public static let presets: [(width: Int, height: Int)] = [(3840, 2160), (2560, 1440), (1920, 1080), (1280, 720)]

    /// "4K", "1080p", … for the common sizes; otherwise "W × H".
    public var shortName: String { OutputResolution.name(forHeight: height) ?? "\(width) × \(height)" }
}

/// Size of a recording or stream relative to the canvas. Never upscales.
public enum OutputResolution: String, Codable, CaseIterable, Sendable {
    case canvas, p2160, p1440, p1080, p720

    public var height: Int? {
        switch self {
        case .canvas: nil
        case .p2160: 2160
        case .p1440: 1440
        case .p1080: 1080
        case .p720: 720
        }
    }

    /// The encoded size for a canvas: same aspect, even dimensions, no larger than the canvas.
    public func size(for canvas: OutputSettings) -> (width: Int, height: Int) {
        guard let target = height, target < canvas.height else { return (canvas.width, canvas.height) }
        let width = Int((Double(canvas.width) * Double(target) / Double(canvas.height)).rounded())
        return (width - width % 2, target)
    }

    /// Whether this is an actual downscale for the canvas (so worth offering).
    public func isAvailable(for canvas: OutputSettings) -> Bool {
        height.map { $0 < canvas.height } ?? true
    }

    static func name(forHeight height: Int) -> String? {
        switch height {
        case 2160: "4K"
        case 1440: "1440p"
        case 1080: "1080p"
        case 720: "720p"
        default: nil
        }
    }
}

public enum Bitrates {
    /// Recording: high quality for editing later.
    public static func recording(height: Int, fps: Int, codec: VideoCodec) -> Int {
        let h264: Int = switch height {
        case 2160...: 60_000
        case 1440..<2160: 32_000
        case 1080..<1440: 16_000
        default: 8_000
        }
        let fpsFactor = fps > 30 ? 1.5 : 1
        let codecFactor = codec == .hevc ? 0.65 : 1
        return Int((Double(h264) * fpsFactor * codecFactor / 1000).rounded()) * 1000
    }

    /// Streaming: in line with YouTube's recommended ingest bitrates (H.264).
    public static func streaming(height: Int, fps: Int) -> Int {
        let high = fps > 30
        return switch height {
        case 2160...: high ? 40_000 : 30_000
        case 1440..<2160: high ? 18_000 : 12_000
        case 1080..<1440: high ? 9_000 : 6_000
        default: high ? 6_000 : 4_000
        }
    }

    public static func gigabytesPerHour(videoKbps: Int, audioKbps: Int) -> Double {
        Double(videoKbps + audioKbps) * 1000 * 3600 / 8 / 1_000_000_000
    }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case h264, hevc
}

public enum RecordingContainer: String, Codable, CaseIterable, Sendable {
    case mov, mp4
}

/// How a recording trades file size for picture quality.
public enum RecordingQuality: String, Codable, CaseIterable, Sendable {
    /// Constant quality (HEVC): the encoder spends bits only where the
    /// picture changes, so a mostly still screen + camera is far smaller than
    /// at a fixed bitrate, and busy scenes still look good.
    case small, balanced, high
    /// A fixed average bitrate and codec, chosen by hand.
    case custom

    /// VideoToolbox quality (0–1) for the constant-quality modes.
    public var encoderQuality: Double? {
        switch self {
        case .small: QualityTuning.small
        case .balanced: QualityTuning.balanced
        case .high: QualityTuning.high
        case .custom: nil
        }
    }

    /// Rough video + audio size in GB per hour for the constant-quality
    /// modes, for a screen and camera. Busier pictures (full-screen video,
    /// games) take more.
    public func gigabytesPerHour(width: Int, height: Int, fps: Int, audioKbps: Int) -> ClosedRange<Double>? {
        let typical: ClosedRange<Double>
        switch self {
        case .small: typical = QualityTuning.smallTypical4K
        case .balanced: typical = QualityTuning.balancedTypical4K
        case .high: typical = QualityTuning.highTypical4K
        case .custom: return nil
        }
        // Bits needed relative to 4K30. Grows slower than the pixel count,
        // since larger frames compress better.
        let scale = (Double(width * height) / (3840 * 2160)).squareRoot() * (fps > 30 ? 1.5 : 1)
        let audio = Bitrates.gigabytesPerHour(videoKbps: 0, audioKbps: audioKbps)
        return (typical.lowerBound * scale + audio)...(typical.upperBound * scale + audio)
    }
}

/// Measured by re-encoding 4K30 screen + camera streams recorded with
/// Parallax. Balanced matches H.264 at 16 Mbps (VMAF) at about a quarter of
/// the size. There's no bitrate cap: VideoToolbox's DataRateLimits steers
/// its quality mode rather than only clipping peaks.
enum QualityTuning {
    static let small = 0.65, balanced = 0.75, high = 0.85
    static let smallTypical4K = 1.0...3.0, balancedTypical4K = 1.5...5.0, highTypical4K = 4.0...11.0
}

/// One file written per recording. The program is what's live, fades
/// included; a scene is recorded on its own whatever is live, e.g. the camera
/// full frame in one file and the screen in another, to edit together later.
public struct RecordingOutput: Codable, Hashable, Sendable {
    /// nil records the program.
    public var sceneID: UUID?
    public var resolution: OutputResolution = .canvas
    /// Used with `.custom` quality.
    public var videoBitrateKbps: Int = 16_000

    public init(sceneID: UUID? = nil, resolution: OutputResolution = .canvas, videoBitrateKbps: Int = 16_000) {
        self.sceneID = sceneID
        self.resolution = resolution
        self.videoBitrateKbps = videoBitrateKbps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecordingOutput()
        sceneID = try c.decodeIfPresent(UUID.self, forKey: .sceneID)
        resolution = try c.decodeIfPresent(OutputResolution.self, forKey: .resolution) ?? d.resolution
        videoBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .videoBitrateKbps) ?? d.videoBitrateKbps
    }

    public var isProgram: Bool { sceneID == nil }
}

public struct RecordingSettings: Codable, Hashable, Sendable {
    public var directoryPath: String
    /// Every file recorded at once, all starting and stopping on the same frame.
    public var outputs: [RecordingOutput] = [RecordingOutput()]
    public var quality: RecordingQuality = .balanced
    /// Codec for `.custom` quality (each output has its own bitrate). The
    /// other modes use HEVC.
    public var codec: VideoCodec = .h264
    public var container: RecordingContainer = .mov
    public var audioBitrateKbps: Int = 256

    public init(directoryPath: String = RecordingSettings.defaultDirectory) {
        self.directoryPath = directoryPath
    }

    /// Settings from before multiple outputs, which recorded only the program.
    private enum LegacyKeys: String, CodingKey { case resolution, videoBitrateKbps }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = RecordingSettings()
        directoryPath = try c.decodeIfPresent(String.self, forKey: .directoryPath) ?? d.directoryPath
        quality = try c.decodeIfPresent(RecordingQuality.self, forKey: .quality) ?? d.quality
        codec = try c.decodeIfPresent(VideoCodec.self, forKey: .codec) ?? d.codec
        container = try c.decodeIfPresent(RecordingContainer.self, forKey: .container) ?? d.container
        audioBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .audioBitrateKbps) ?? d.audioBitrateKbps
        if let outputs = try c.decodeIfPresent([RecordingOutput].self, forKey: .outputs) {
            self.outputs = outputs
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let program = RecordingOutput()
            outputs = [RecordingOutput(
                resolution: try legacy.decodeIfPresent(OutputResolution.self, forKey: .resolution) ?? program.resolution,
                videoBitrateKbps: try legacy.decodeIfPresent(Int.self, forKey: .videoBitrateKbps) ?? program.videoBitrateKbps)]
        }
    }

    /// The output recording `sceneID` (nil for the program), if it's on.
    public func output(for sceneID: UUID?) -> RecordingOutput? {
        outputs.first { $0.sceneID == sceneID }
    }

    /// Turns recording `sceneID` (nil for the program) on or off, keeping its
    /// place and settings stable. New outputs start at the program's settings.
    public mutating func setRecording(_ sceneID: UUID?, _ on: Bool) {
        let index = outputs.firstIndex { $0.sceneID == sceneID }
        if on, index == nil {
            var output = outputs.first(where: \.isProgram) ?? outputs.first ?? RecordingOutput()
            output.sceneID = sceneID
            if sceneID == nil { outputs.insert(output, at: 0) } else { outputs.append(output) }
        } else if !on, let index {
            outputs.remove(at: index)
        }
    }

    /// File names (without extension) for one take, given each output's
    /// scene name (nil for the program). The program on its own keeps the
    /// plain "Parallax <stamp>"; otherwise each name ends with what it
    /// records, made safe for Finder and unique within the take.
    public static func fileNames(stamp: String, scenes: [String?]) -> [String] {
        let base = "Parallax \(stamp)"
        if scenes == [nil] { return [base] }
        var used: Set<String> = []
        return scenes.map { scene in
            var label = (scene ?? "Main feed")
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespaces)
            if label.isEmpty { label = "Scene" }
            let unique = used.contains(label)
                ? (2...).lazy.map { "\(label) \($0)" }.first { !used.contains($0) }!
                : label
            used.insert(unique)
            return "\(base) - \(unique)"
        }
    }

    /// The codec actually used: HEVC unless the bitrate is chosen by hand.
    public var effectiveCodec: VideoCodec { quality == .custom ? codec : .hevc }

    public static var defaultDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Movies/Parallax", directoryHint: .isDirectory).path
    }
}

public enum TransitionKind: String, Codable, CaseIterable, Sendable {
    case cut, fade
}

public struct TransitionSettings: Codable, Hashable, Sendable {
    public var kind: TransitionKind = .fade
    public var durationMs: Int = 300

    public init(kind: TransitionKind = .fade, durationMs: Int = 300) {
        self.kind = kind
        self.durationMs = durationMs
    }
}

/// What Parallax sends to parallax-server, which relays it unchanged to
/// each platform. Usually smaller than the canvas and the recording.
public struct StreamSettings: Codable, Hashable, Sendable {
    public var resolution: OutputResolution = .p1080
    public var videoBitrateKbps: Int = 6_000
    public var audioBitrateKbps: Int = 160
    public var keyframeIntervalSeconds: Int = 2
    /// Turn the video bitrate down while the stream can't keep up, and back
    /// up once it can. `videoBitrateKbps` is then the most it sends.
    public var adaptiveBitrate = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StreamSettings()
        resolution = try c.decodeIfPresent(OutputResolution.self, forKey: .resolution) ?? d.resolution
        videoBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .videoBitrateKbps) ?? d.videoBitrateKbps
        audioBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .audioBitrateKbps) ?? d.audioBitrateKbps
        keyframeIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .keyframeIntervalSeconds) ?? d.keyframeIntervalSeconds
        adaptiveBitrate = try c.decodeIfPresent(Bool.self, forKey: .adaptiveBitrate) ?? d.adaptiveBitrate
    }
}

/// Who can watch, for platforms that create a video per broadcast (YouTube).
public enum BroadcastPrivacy: String, Codable, CaseIterable, Sendable {
    case `public`, unlisted, `private`

    public var displayName: String { rawValue.capitalized }
}

/// Where parallax-server runs.
public enum ServerMode: String, Codable, CaseIterable, Sendable {
    /// Parallax runs it on this Mac while the app is open.
    case local
    /// One you run yourself, at `serverURL`.
    case remote
}

public struct BroadcastSettings: Codable, Hashable, Sendable {
    public var serverMode = ServerMode.local
    /// Base URL of a remote parallax-server. Empty means offline (or mock).
    public var serverURL: String = ""
    /// Use the built-in fake server (generated chat) when no URL is set.
    public var useMockServer = false
    public var stream = StreamSettings()
    /// Title for the next broadcast, where the platform asks for one (YouTube, X, LinkedIn).
    public var title = ""
    public var privacy = BroadcastPrivacy.unlisted
    /// Image file to use as the thumbnail, where the platform takes one (YouTube, X, LinkedIn).
    public var thumbnailPath: String?
    /// What the post announcing a LinkedIn stream says. LinkedIn requires
    /// one, so the title stands in when this is empty.
    public var linkedInPost = ""
    /// Which of LinkedIn's regions takes the video (see `LinkedInSchedule.regions`).
    public var linkedInRegion = LinkedInSchedule.regions[0].id
    /// Destinations checked last time. Nil until you pick, which means each
    /// destination's own default.
    public var destinationIDs: [String]?

    public init(serverURL: String = "") {
        self.serverURL = serverURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        // Profiles from before the built-in server keep the server they set up.
        serverMode = try c.decodeIfPresent(ServerMode.self, forKey: .serverMode) ?? (serverURL.isEmpty ? .local : .remote)
        useMockServer = try c.decodeIfPresent(Bool.self, forKey: .useMockServer) ?? false
        stream = try c.decodeIfPresent(StreamSettings.self, forKey: .stream) ?? StreamSettings()
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        privacy = try c.decodeIfPresent(BroadcastPrivacy.self, forKey: .privacy) ?? .unlisted
        thumbnailPath = try c.decodeIfPresent(String.self, forKey: .thumbnailPath)
        linkedInPost = try c.decodeIfPresent(String.self, forKey: .linkedInPost) ?? ""
        linkedInRegion = try c.decodeIfPresent(String.self, forKey: .linkedInRegion) ?? LinkedInSchedule.regions[0].id
        destinationIDs = try c.decodeIfPresent([String].self, forKey: .destinationIDs)
    }
}

/// Where to play the program audio so you can hear it (headphones, usually).
public struct MonitorSettings: Codable, Hashable, Sendable {
    public enum Output: Codable, Hashable, Sendable {
        case off
        case systemDefault
        /// A Core Audio device UID, stable across reboots and reconnects.
        case device(uid: String)
    }

    /// What you hear: exactly what goes out, or your own balance of the inputs.
    public enum Mix: String, Codable, Hashable, Sendable {
        case program
        case custom
    }

    public var output: Output = .off
    /// 0...1
    public var volume: Double = 0.8
    public var mix: Mix = .program
    /// Per-input level for the custom mix, 0...1 on top of the input's stream
    /// level. Inputs without an entry play at 1. Kept while hearing the program
    /// so switching back restores your balance.
    public var levels: [UUID: Double] = [:]

    public init(output: Output = .off, volume: Double = 0.8, mix: Mix = .program, levels: [UUID: Double] = [:]) {
        self.output = output
        self.volume = volume
        self.mix = mix
        self.levels = levels
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MonitorSettings()
        output = try c.decodeIfPresent(Output.self, forKey: .output) ?? d.output
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? d.volume
        mix = try c.decodeIfPresent(Mix.self, forKey: .mix) ?? d.mix
        levels = try c.decodeIfPresent([UUID: Double].self, forKey: .levels) ?? d.levels
    }

    public func level(for id: UUID) -> Double { levels[id] ?? 1 }

    /// Per-input gains for the monitor, or nil when it plays the program mix.
    public var customGains: [UUID: Float]? {
        mix == .custom ? levels.mapValues { Float(min(1, max(0, $0))) } : nil
    }
}

/// Text size of the on-stream chat feed; each step is 25% bigger.
public enum ChatTextSize: String, Codable, CaseIterable, Identifiable, Sendable {
    case small, medium, large

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    public var scale: Double {
        switch self {
        case .small: 1
        case .medium: 1.25
        case .large: 1.5
        }
    }
}

/// Everything the user configures, persisted as one JSON document.
public struct Profile: Codable, Hashable, Sendable {
    public var version: Int = 1
    public var videoSources: [VideoSource] = []
    public var audioSources: [AudioSource] = []
    public var scenes: [StudioScene] = []
    public var programSceneID: UUID?
    public var output = OutputSettings()
    public var recording = RecordingSettings()
    public var transition = TransitionSettings()
    public var broadcast = BroadcastSettings()
    public var monitor = MonitorSettings()
    public var chatTextSize = ChatTextSize.small
    public var musicMode = MusicMode.library

    public init() {}

    // Every field is optional on disk so profiles saved by older builds
    // still load after new settings are added.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Profile()
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? d.version
        videoSources = try c.decodeIfPresent([VideoSource].self, forKey: .videoSources) ?? d.videoSources
        audioSources = try c.decodeIfPresent([AudioSource].self, forKey: .audioSources) ?? d.audioSources
        scenes = try c.decodeIfPresent([StudioScene].self, forKey: .scenes) ?? d.scenes
        programSceneID = try c.decodeIfPresent(UUID.self, forKey: .programSceneID)
        output = try c.decodeIfPresent(OutputSettings.self, forKey: .output) ?? d.output
        recording = try c.decodeIfPresent(RecordingSettings.self, forKey: .recording) ?? d.recording
        transition = try c.decodeIfPresent(TransitionSettings.self, forKey: .transition) ?? d.transition
        broadcast = try c.decodeIfPresent(BroadcastSettings.self, forKey: .broadcast) ?? d.broadcast
        monitor = try c.decodeIfPresent(MonitorSettings.self, forKey: .monitor) ?? d.monitor
        chatTextSize = try c.decodeIfPresent(ChatTextSize.self, forKey: .chatTextSize) ?? d.chatTextSize
        musicMode = try c.decodeIfPresent(MusicMode.self, forKey: .musicMode) ?? d.musicMode
    }

    public static func makeDefault() -> Profile {
        var p = Profile()
        let scene = StudioScene(name: "Main")
        p.scenes = [scene, StudioScene(name: "Screen Share"), StudioScene(name: "Be Right Back")]
        p.programSceneID = scene.id
        return p
    }

    public func videoSource(_ id: UUID) -> VideoSource? { videoSources.first { $0.id == id } }

    /// The audio inputs that run: only the music input for the current music mode.
    public var activeAudioSources: [AudioSource] {
        audioSources.filter {
            switch $0.kind {
            case .music: musicMode == .library
            case .webPlayer: musicMode == .sunoPlayer
            default: true
            }
        }
    }

    /// Every profile has a System Audio channel, so its fader is always in
    /// the mixer. It's added muted, so the stream doesn't change until you
    /// turn it on.
    public mutating func ensureSystemAudioSource() {
        guard !audioSources.contains(where: { $0.kind == .systemAudio }) else { return }
        audioSources.append(AudioSource(name: "System Audio", kind: .systemAudio, isMuted: true, channelMode: .stereo))
    }

    /// The input music plays through in the current mode, if it's been added.
    public var musicSource: AudioSource? {
        let kind: AudioSourceKind = musicMode == .library ? .music : .webPlayer
        return audioSources.first { $0.kind == kind }
    }
    public func scene(_ id: UUID?) -> StudioScene? { scenes.first { $0.id == id } }
}

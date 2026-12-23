import AppKit
import AVFoundation
import Foundation
import Observation
import ParallaxCore
import ParallaxMedia
import ParallaxRemote

/// The single source of truth for the UI. Every edit goes through `profile`,
/// which is pushed to the media engine and saved.
@Observable
final class AppModel {
    var profile: Profile {
        didSet {
            guard profile != oldValue else { return }
            engine.apply(profile)
            scheduleSave()
        }
    }

    let devices = DeviceCatalog()
    let broadcast = BroadcastModel()
    let music: MusicModel
    /// parallax-server run by the app, when Settings › Server says "This Mac".
    let localServer: LocalServer
    /// Server token and platform settings, kept next to the profile.
    let secrets: SecretStore
    /// Platform settings for `localServer` (from `secrets`).
    private(set) var localServerCredentials: LocalServerCredentials
    var selectedItemID: UUID?
    var levels: [UUID: AudioLevel] = [:]
    var masterLevel = AudioLevel.silent
    var recordingStartedAt: Date?
    /// Asking what to record, by the Record button.
    var showingRecordPicker = false
    /// Sending video to the server; nil when not streaming.
    var uplinkState: UplinkState?
    /// The latest once-a-second reading of the uplink; nil unless sending.
    private(set) var uplinkStats: UplinkStats?
    /// When the uplink last gave up on packets or skipped a frame.
    private(set) var uplinkDroppedAt: Date?
    /// The last recording's files (more than one if a file failed partway).
    var lastRecordingURLs: [URL] = []
    var sourceErrors: [UUID: String] = [:]
    var banner: String?
    var monitorError: String?
    /// Effects on the stream right now, for the board.
    private(set) var playingEffects: Set<StreamEffect> = []
    /// Effects whose hotkey is ours; another app may have taken one.
    private(set) var effectHotKeys: Set<StreamEffect> = []
    @ObservationIgnored private let hotKeys = GlobalHotKeys()
    @ObservationIgnored private var effectEnds: [StreamEffect: Task<Void, Never>] = [:]
    /// A permission the user needs to grant; drives the permission sheet.
    var permissionPrompt: Permission? {
        didSet { if let permissionPrompt { shownPermission = permissionPrompt } }
    }
    @ObservationIgnored private var isRelaunching = false
    /// Permissions the user said "Not Now" to; not prompted again until they ask.
    @ObservationIgnored private var snoozedPermissions: Set<Permission> = []

    @ObservationIgnored let engine = MediaEngine()
    /// Set by the window so layout edits land in Edit › Undo.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var lastUndo: (key: String, time: Date)?
    @ObservationIgnored private let store = ProfileStore()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var uplinkGeneration = 0

    init() {
        let firstRun = !FileManager.default.fileExists(atPath: store.url.path)
        var loaded = store.load()
        loaded.ensureSystemAudioSource()
        profile = loaded
        let directory = store.url.deletingLastPathComponent()
        secrets = SecretStore(url: directory.appending(path: "secrets.json"))
        // A scratch profile (PARALLAX_PROFILE) starts empty instead of
        // reading, and prompting for, what older builds kept in the Keychain.
        if ProcessInfo.processInfo.environment["PARALLAX_PROFILE"] == nil {
            secrets.importFromKeychain([BroadcastModel.serverTokenAccount, LocalServerCredentials.secretAccount])
        }
        localServerCredentials = LocalServerCredentials.load(from: secrets)
        // Next to the profile, so a scratch profile (PARALLAX_PROFILE) gets its own sign-ins.
        localServer = LocalServer(directory: directory.appending(path: "Server"))
        // One library for every profile, scratch ones included, so songs
        // downloaded while trying a test build stay.
        music = MusicModel(player: engine.music)
        engine.onLevels = { [weak self] levels in
            self?.levels = levels.inputs
            self?.masterLevel = levels.master
        }
        engine.onSourceIssue = { [weak self] id, issue in
            guard let self else { return }
            switch issue {
            case .permissionDenied(let permission, let askedJustNow):
                // A source can fail for a moment around a grant; don't nag if access is there now.
                if permission.status == .granted {
                    permissionGranted(permission)
                    return
                }
                sourceErrors[id] = "\(permission.title) access is off. Click to fix."
                if askedJustNow {
                    // The user just answered macOS's own prompt; don't pile on.
                    snoozedPermissions.insert(permission)
                } else if permission == .screenRecording, !Permission.hasRequestedScreenRecording {
                    // First time: let macOS show its prompt (it has its own
                    // Open System Settings button) instead of ours.
                    snoozedPermissions.insert(permission)
                    Task { await permission.request() }
                } else if permissionPrompt == nil, !snoozedPermissions.contains(permission) {
                    permissionPrompt = permission
                }
            case .failed(let message):
                sourceErrors[id] = message
                banner = message
            case .waiting(let message):
                // Not an error: the source reconnects by itself. Show it on
                // the source's row only.
                sourceErrors[id] = message
            case .recovered:
                sourceErrors[id] = nil
            }
        }
        music.mode = profile.musicMode
        music.ensureOutput = { [weak self] in self?.ensureMusicSource() }
        music.onProblem = { [weak self] in self?.banner = $0 }
        engine.onRecordingProblem = { [weak self] message, stopped in
            guard let self else { return }
            banner = message
            if stopped { Task { await self.stopRecording() } }
        }
        broadcast.onChatChanged = { [weak self] in self?.refreshChatOverlay() }
        broadcast.onNewMessage = { [weak self] message in
            let emoji = ChatEmoji.all(in: message.text)
            if !emoji.isEmpty { self?.engine.stormEmoji(emoji) }
        }
        broadcast.onStatusChanged = { [weak self] in
            guard let self else { return }
            resumeUplinkIfNeeded()
            engine.setRelayLag(ms: broadcast.relayLagMs, kbps: broadcast.slowestRelay?.bitrateKbps ?? 0)
        }
        localServer.onStateChanged = { [weak self] _ in self?.updateBroadcastConnection() }
        // Save identities that sources re-found (renumbered display, replugged
        // camera) so the next launch goes straight to the right device.
        engine.onVideoSourceResolved = { [weak self] id, kind in
            guard let self, let i = profile.videoSources.firstIndex(where: { $0.id == id }) else { return }
            profile.videoSources[i].kind = kind
        }
        engine.onAudioSourceResolved = { [weak self] id, kind in
            guard let self, let i = profile.audioSources.firstIndex(where: { $0.id == id }) else { return }
            profile.audioSources[i].kind = kind
        }
        engine.onMonitorStateChanged = { [weak self] in self?.monitorError = self?.engine.monitorError }
        // Follow device changes: a plugged-in headset, a new system default.
        devices.onOutputsChanged = { [weak self] in
            guard let self, profile.monitor.output != .off else { return }
            engine.restartMonitor()
        }
        if firstRun { addDefaultDevices() }
        engine.apply(profile)
        engine.setProgram(profile.programSceneID, transition: TransitionSettings(kind: .cut))
        connectBroadcast()
        engine.prepareEffects()
        for effect in StreamEffect.allCases where hotKeys.add(digit: effect.digit, action: { [weak self] in self?.trigger(effect) }) {
            effectHotKeys.insert(effect)
        }
        hotKeys.add(digit: 0) { [weak self] in self?.stopEffects() }
        #if DEBUG
        // Lets screenshots show selection chrome without driving the mouse.
        if ProcessInfo.processInfo.environment["PARALLAX_DEBUG_SELECT_TOP"] != nil {
            selectedItemID = programScene?.items.last?.id
        }
        // Repeatedly switches the canvas between 1080p and 4K, which restarts
        // cameras; used to reproduce restart races.
        if let flips = ProcessInfo.processInfo.environment["PARALLAX_DEBUG_CANVAS_FLIPS"].flatMap(Int.init) {
            Task { [weak self] in
                for i in 0..<flips {
                    try? await Task.sleep(for: .milliseconds(1500))
                    // Width then height as separate edits, like the old Canvas picker did.
                    let target = i % 2 == 0 ? (3840, 2160) : (1920, 1080)
                    self?.profile.output.width = target.0
                    self?.profile.output.height = target.1
                }
            }
        }
        if let raw = ProcessInfo.processInfo.environment["PARALLAX_DEBUG_PERMISSION"] {
            permissionPrompt = Permission(rawValue: raw)
        }
        // Clicks through X's Live Studio as Go Live would, short of Go Live.
        // "fail" then reports a made-up failure, to see the warning.
        if let mode = ProcessInfo.processInfo.environment["PARALLAX_DEBUG_X_LIVE_STUDIO_DRY_RUN"] {
            let settings = profile.broadcast
            Task {
                await broadcast.goLiveOnX(title: settings.title.isEmpty ? "Parallax dry run" : settings.title,
                                          thumbnailPath: settings.thumbnailPath, dryRun: true)
                if mode == "fail" { broadcast.reportXGoLiveProblem("Test failure from the dry run.") }
            }
        }
        // Goes to where End Broadcast would end the stream on X and finds
        // the end button without clicking it. Safe while live; with nothing
        // live it says so.
        if ProcessInfo.processInfo.environment["PARALLAX_DEBUG_END_DRY_RUN"] != nil {
            Task { await broadcast.endOnX(dryRun: true) }
        }
        // Logs what's on an X Live Studio page, without clicking anything.
        if let url = ProcessInfo.processInfo.environment["PARALLAX_DEBUG_X_INSPECT"].flatMap(URL.init(string:)) {
            Task { await broadcast.inspectX(url) }
        }
        #endif
    }

    private func addDefaultDevices() {
        if let mic = AVCaptureDevice.default(for: .audio) {
            addAudioSource(kind: .device(uniqueID: mic.uniqueID, name: mic.localizedName, modelID: mic.modelID), name: mic.localizedName)
        }
        if let camera = AVCaptureDevice.default(for: .video) {
            addVideoSource(kind: .camera(uniqueID: camera.uniqueID, name: camera.localizedName, modelID: camera.modelID),
                           name: camera.localizedName)
        }
        selectedItemID = nil
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            do { try store.save(profile) } catch { banner = "Couldn't save settings: \(error.localizedDescription)" }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        try? store.save(profile)
        music.saveNow()
    }

    // MARK: Undo

    /// Runs `body` as one undoable step. Repeated calls with the same `key`
    /// within a second (slider drags, preview drags) coalesce into one step.
    func edit(_ name: String, key: String? = nil, _ body: () -> Void) {
        let before = profile
        body()
        guard profile != before else { return }
        let now = Date()
        if let key, let last = lastUndo, last.key == key, now.timeIntervalSince(last.time) < 1 {
            lastUndo = (key, now)
            return
        }
        lastUndo = key.map { ($0, now) }
        registerUndo(name, restoring: before)
    }

    private func registerUndo(_ name: String, restoring snapshot: Profile) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            let current = model.profile
            model.restore(snapshot)
            model.registerUndo(name, restoring: current)
        }
        undoManager.setActionName(name)
    }

    /// Restores layout and settings but stays on the scene that's live now,
    /// so undo never cuts the program to a different scene.
    private func restore(_ snapshot: Profile) {
        lastUndo = nil
        let live = profile.programSceneID
        var next = snapshot
        if next.scene(live) != nil { next.programSceneID = live }
        // Audio changes aren't undo steps, so undoing a layout edit mustn't
        // roll back a fader (or remove the input music is playing through).
        next.audioSources = profile.audioSources
        next.musicMode = profile.musicMode
        next.effects = profile.effects
        profile = next
        if next.programSceneID != live { engine.setProgram(next.programSceneID, transition: profile.transition) }
        if selectedItem == nil { selectedItemID = nil }
    }

    // MARK: Scenes

    var programScene: StudioScene? { profile.scene(profile.programSceneID) }

    func selectScene(_ id: UUID) {
        guard id != profile.programSceneID else { return }
        profile.programSceneID = id
        selectedItemID = nil
        engine.setProgram(id, transition: profile.transition)
    }

    func addScene(_ template: SceneTemplate = .blank) {
        edit("New Scene") {
            let camera = template.needsCamera ? cameraSourceID() : nil
            let screen = template.needsScreen ? screenSourceID() : nil
            var scene = StudioScene(name: template == .blank ? uniqueSceneName("Scene") : uniqueSceneName(template.title))
            scene.items = template.items(camera: camera, screen: screen)
            profile.scenes.append(scene)
            selectScene(scene.id)
        }
    }

    private func uniqueSceneName(_ base: String) -> String {
        let names = Set(profile.scenes.map(\.name))
        if !names.contains(base) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) }!
    }

    /// The camera already used in the profile, else the system default.
    private func cameraSourceID() -> UUID? {
        if let existing = profile.videoSources.first(where: { if case .camera = $0.kind { true } else { false } }) {
            return existing.id
        }
        guard let device = AVCaptureDevice.default(for: .video) else { return nil }
        let source = VideoSource(name: device.localizedName,
                                 kind: .camera(uniqueID: device.uniqueID, name: device.localizedName, modelID: device.modelID))
        profile.videoSources.append(source)
        return source.id
    }

    /// The display already used in the profile, else the main display.
    private func screenSourceID() -> UUID? {
        if let existing = profile.videoSources.first(where: { if case .display = $0.kind { true } else { false } }) {
            return existing.id
        }
        let main = devices.displays.first { $0.id == CGMainDisplayID() }
        let source = VideoSource(name: main?.name ?? NSScreen.main?.localizedName ?? "Display",
                                 kind: main?.kind ?? .display(displayID: CGMainDisplayID()))
        profile.videoSources.append(source)
        return source.id
    }

    func duplicateScene(_ id: UUID) {
        guard let index = profile.scenes.firstIndex(where: { $0.id == id }) else { return }
        edit("Duplicate Scene") {
            var copy = profile.scenes[index]
            copy.id = UUID()
            copy.name = uniqueSceneName(copy.name + " Copy")
            copy.items = copy.items.map { var item = $0; item.id = UUID(); return item }
            profile.scenes.insert(copy, at: index + 1)
        }
    }

    func deleteScene(_ id: UUID) {
        guard profile.scenes.count > 1, let index = profile.scenes.firstIndex(where: { $0.id == id }) else { return }
        edit("Delete Scene") {
            if profile.programSceneID == id {
                selectScene(profile.scenes[index == 0 ? 1 : index - 1].id)
            }
            profile.scenes.remove(at: index)
            profile.recording.setRecording(id, false)
            pruneUnusedVideoSources()
        }
    }

    func renameScene(_ id: UUID, to name: String) {
        edit("Rename Scene") { updateScene(id) { $0.name = name } }
    }

    func moveScenes(from: IndexSet, to: Int) {
        edit("Reorder Scenes") { profile.scenes.move(fromOffsets: from, toOffset: to) }
    }

    private func updateScene(_ id: UUID?, _ body: (inout StudioScene) -> Void) {
        guard let index = profile.scenes.firstIndex(where: { $0.id == id }) else { return }
        body(&profile.scenes[index])
    }

    // MARK: Scene items

    var selectedItem: SceneItem? { programScene?.items.first { $0.id == selectedItemID } }

    func addVideoSource(kind: VideoSourceKind, name: String) {
        edit("Add Source") { addVideoSourceWithoutUndo(kind: kind, name: name) }
    }

    private func addVideoSourceWithoutUndo(kind: VideoSourceKind, name: String) {
        let source: VideoSource
        // Same physical device (or same overlay kind) reuses the existing source.
        let reusable = { (existing: VideoSource) -> Bool in
            if let key = kind.deviceKey { return existing.kind.deviceKey == key }
            // One countdown or starting-soon screen, however it's been set up since.
            if case .countdown = kind, case .countdown = existing.kind { return true }
            if case .startingSoon = kind, case .startingSoon = existing.kind { return true }
            return existing.kind == kind && !kind.allowsDuplicates
        }
        if let existing = profile.videoSources.first(where: reusable) {
            source = existing
        } else {
            source = VideoSource(name: name, kind: kind)
            profile.videoSources.append(source)
        }
        insertItem(for: source.id)
    }

    func addExistingSource(_ sourceID: UUID) {
        edit("Add Source") { insertItem(for: sourceID) }
    }

    private func insertItem(for sourceID: UUID) {
        guard let source = profile.videoSource(sourceID) else { return }
        let isEmpty = programScene?.items.isEmpty ?? true
        var item = SceneItem(sourceID: sourceID)
        switch source.kind {
        case .camera:
            item.contentMode = .fill
            if !isEmpty {
                item.frame = LayoutPreset.pipTopRight.rect
                item.cornerRadius = 0.08
            }
        case .color: item.contentMode = .stretch
        case .chatFeed: item.frame = ChatPlacement.right.rect
        case .featuredChat: item.frame = NormalizedRect(x: 0.05, y: 0.74, width: 0.9, height: 0.2)
        default: break
        }
        updateScene(profile.programSceneID) { scene in
            if case .color = source.kind { scene.items.insert(item, at: 0) } else { scene.items.append(item) }
        }
        selectedItemID = item.id
        if case .chatFeed = source.kind { refreshChatOverlay() }
        if case .featuredChat = source.kind { refreshChatOverlay() }
    }

    /// Edits an item in the live scene. Rapid edits under the same `undo`
    /// name coalesce, so a whole drag is one undo step.
    func updateItem(_ id: UUID, undo name: String = "Edit Source", _ body: (inout SceneItem) -> Void) {
        edit(name, key: "\(name)-\(id)") {
            updateScene(profile.programSceneID) { scene in
                guard let i = scene.items.firstIndex(where: { $0.id == id }) else { return }
                body(&scene.items[i])
            }
        }
    }

    func removeItem(_ id: UUID) {
        edit("Remove Source") {
            updateScene(profile.programSceneID) { $0.items.removeAll { $0.id == id } }
            if selectedItemID == id { selectedItemID = nil }
            pruneUnusedVideoSources()
        }
    }

    /// Moves an item toward the top (+1) or bottom (-1) of the stack.
    func moveItem(_ id: UUID, by offset: Int) {
        edit("Reorder Sources") {
            updateScene(profile.programSceneID) { scene in
                guard let i = scene.items.firstIndex(where: { $0.id == id }) else { return }
                let j = min(max(0, i + offset), scene.items.count - 1)
                scene.items.swapAt(i, j)
            }
        }
    }

    /// Reorders using offsets in the sources list, which shows the top item first.
    func moveItemsInList(from: IndexSet, to: Int) {
        edit("Reorder Sources") {
            updateScene(profile.programSceneID) { scene in
                var listed = Array(scene.items.reversed())
                listed.move(fromOffsets: from, toOffset: to)
                scene.items = listed.reversed()
            }
        }
    }

    /// Points an item at a different source (e.g. another display) while
    /// keeping its layout and style.
    func replaceSource(of itemID: UUID, with kind: VideoSourceKind, name: String) {
        edit("Change Source") {
            let sourceID: UUID
            if let existing = profile.videoSources.first(where: { $0.kind.deviceKey != nil && $0.kind.deviceKey == kind.deviceKey }) {
                sourceID = existing.id
            } else {
                let source = VideoSource(name: name, kind: kind)
                profile.videoSources.append(source)
                sourceID = source.id
            }
            updateScene(profile.programSceneID) { scene in
                guard let i = scene.items.firstIndex(where: { $0.id == itemID }) else { return }
                scene.items[i].sourceID = sourceID
            }
            pruneUnusedVideoSources()
        }
    }

    /// Crops in place: the kept part of the image stays where it is and the
    /// box resizes around it.
    func setCrop(_ id: UUID, _ edge: WritableKeyPath<CropInsets, Double>, to value: Double) {
        guard let item = programScene?.items.first(where: { $0.id == id }) else { return }
        var crop = item.crop
        crop[keyPath: edge] = value
        let canvas = CGSize(width: profile.output.width, height: profile.output.height)
        let updated = engine.sourceSize(item.sourceID).map { item.withCrop(crop, sourceSize: $0, canvas: canvas) }
        updateItem(id, undo: "Crop Source") { current in
            if let updated {
                current.crop = updated.crop
                current.frame = updated.frame
            } else {
                current.crop = crop
            }
        }
    }

    func nudgeSelected(dx: Double, dy: Double) {
        guard let id = selectedItemID else { return }
        updateItem(id, undo: "Move Source") { item in
            item.frame.x += dx
            item.frame.y += dy
            item.frame = item.frame.clamped()
        }
    }

    func updateVideoSource(_ id: UUID, _ body: (inout VideoSource) -> Void) {
        guard let i = profile.videoSources.firstIndex(where: { $0.id == id }) else { return }
        edit("Edit Source", key: "source-\(id)") { body(&profile.videoSources[i]) }
    }

    /// Sources not placed in any scene stop capturing.
    private func pruneUnusedVideoSources() {
        let used = Set(profile.scenes.flatMap { $0.items.map(\.sourceID) })
        profile.videoSources.removeAll { !used.contains($0.id) }
        sourceErrors = sourceErrors.filter { id, _ in used.contains(id) || profile.audioSources.contains { $0.id == id } }
    }

    // MARK: Audio

    func addAudioSource(kind: AudioSourceKind, name: String) {
        guard !profile.audioSources.contains(where: { $0.kind.deviceKey == kind.deviceKey }) else { return }
        profile.audioSources.append(AudioSource(name: name, kind: kind, channelMode: kind == .systemAudio ? .stereo : .mono))
    }

    func updateAudioSource(_ id: UUID, _ body: (inout AudioSource) -> Void) {
        guard let i = profile.audioSources.firstIndex(where: { $0.id == id }) else { return }
        body(&profile.audioSources[i])
    }

    func removeAudioSource(_ id: UUID) {
        if profile.audioSources.first(where: { $0.id == id })?.kind == .music { music.stop() }
        profile.audioSources.removeAll { $0.id == id }
        profile.monitor.levels[id] = nil
        sourceErrors[id] = nil
    }

    // MARK: Music

    static let musicVolumeRange: ClosedRange<Double> = -40...6
    /// Music starts well under your voice.
    private static let defaultMusicGainDB = -12.0

    /// The mixer input music plays through in the current mode.
    var musicSource: AudioSource? { profile.musicSource }

    /// Adds the current mode's music input to the mixer if it isn't there,
    /// ducking under your mic from the start.
    func ensureMusicSource() {
        guard musicSource == nil else { return }
        let (kind, name): (AudioSourceKind, String) = profile.musicMode == .library ? (.music, "Music") : (.webPlayer, "Suno Player")
        // Music kept out of recordings in one mode stays out in the other.
        let otherMusic = profile.audioSources.first { $0.kind == .music || $0.kind == .webPlayer }
        profile.audioSources.append(AudioSource(name: name, kind: kind, gainDB: Self.defaultMusicGainDB,
                                                channelMode: .stereo, duck: DuckSettings(isEnabled: true),
                                                isInRecording: otherMusic?.isInRecording ?? true))
    }

    /// Switches between the music library and Suno's own web player.
    func setMusicMode(_ mode: MusicMode) {
        guard mode != profile.musicMode else { return }
        profile.musicMode = mode
        music.mode = mode
        if mode == .sunoPlayer {
            ensureMusicSource()
            music.openSuno()
        }
    }

    var musicVolumeDB: Double { musicSource?.gainDB ?? Self.defaultMusicGainDB }

    func setMusicVolume(_ db: Double) {
        ensureMusicSource()
        guard let id = musicSource?.id else { return }
        updateAudioSource(id) { $0.gainDB = min(max(db, -60), 20) }
    }

    // MARK: Effects

    /// Plays `effect` over the stream. One that stays on turns off if it's on.
    func trigger(_ effect: StreamEffect) {
        effectEnds[effect]?.cancel()
        guard let seconds = effect.seconds else {
            if playingEffects.remove(effect) != nil {
                engine.release(effect)
            } else {
                playingEffects.insert(effect)
                engine.play(effect, settings: profile.effects)
            }
            return
        }
        playingEffects.insert(effect)
        engine.play(effect, settings: profile.effects)
        effectEnds[effect] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.playingEffects.remove(effect) }
        }
    }

    func stopEffects() {
        effectEnds.values.forEach { $0.cancel() }
        effectEnds = [:]
        playingEffects = []
        engine.stopEffects()
    }

    // MARK: Permissions

    /// Called once macOS reports the permission granted: restart the captures
    /// that failed without it.
    @ObservationIgnored private var shownPermission: Permission?

    /// However the sheet closed (Not Now, Esc, granted), don't reopen it on
    /// its own this session unless access is still missing and the user asks.
    func permissionSheetDismissed() {
        if let shown = shownPermission, shown.status != .granted { snoozedPermissions.insert(shown) }
        shownPermission = nil
    }

    /// Opens the permission sheet on request (e.g. from a source's warning icon).
    func showPermission(_ permission: Permission) {
        snoozedPermissions.remove(permission)
        if permission.status == .granted {
            permissionGranted(permission)
        } else {
            permissionPrompt = permission
        }
    }

    func permissionGranted(_ permission: Permission) {
        snoozedPermissions.remove(permission)
        let affected = Set(profile.videoSources.filter { $0.kind.permission == permission }.map(\.id)
            + profile.audioSources.filter { $0.kind.permission == permission }.map(\.id))
        sourceErrors = sourceErrors.filter { !affected.contains($0.key) }
        engine.restartSources(needing: permission)
        if permissionPrompt == permission { permissionPrompt = nil }
    }

    /// Screen recording access only applies to a new process, so offer to
    /// relaunch. Any recording in progress is finished first.
    func relaunch() {
        guard !isRelaunching else { return }
        isRelaunching = true
        saveNow()
        // An open sheet makes AppKit refuse to terminate, which would leave
        // this copy running next to the new one.
        permissionPrompt = nil
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let url = Bundle.main.bundleURL
        Task {
            await stopRecording()
            saveNow()
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            quitKeepsBroadcast = true
            NSApp.terminate(nil)
            // Backstop in case something still vetoes termination.
            try? await Task.sleep(for: .seconds(2))
            exit(0)
        }
    }

    // MARK: Recording

    var isRecording: Bool { recordingStartedAt != nil }

    /// Names of the sources the stream has but the recording leaves out.
    var recordingLeavesOut: [String] {
        profile.videoSources.filter { !$0.isInRecording }.map(\.name)
            + profile.activeAudioSources.filter { !$0.isInRecording }.map(\.name)
    }

    /// The Record button and ⇧⌘R: stops a recording, or asks what to record.
    func toggleRecording() {
        if isRecording {
            Task { await stopRecording() }
        } else {
            showingRecordPicker = true
        }
    }

    /// Starts recording what's chosen in the record picker.
    func startRecording() {
        guard !isRecording else { return }
        showingRecordPicker = false
        do {
            _ = try engine.startRecording(profile.recording)
            recordingStartedAt = Date()
            lastRecordingURLs = []
        } catch {
            banner = error.localizedDescription
        }
    }

    func stopRecording() async {
        guard isRecording else { return }
        recordingStartedAt = nil
        do {
            let result = try await engine.stopRecording()
            lastRecordingURLs = result.files
            if let problem = result.problem { banner = problem }
        } catch {
            banner = "Recording failed: \(error.localizedDescription)"
        }
    }

    /// Whether `sceneID` (nil for the program) is recorded to its own file.
    func isRecordingOutput(_ sceneID: UUID?) -> Bool {
        profile.recording.output(for: sceneID) != nil
    }

    func setRecordingOutput(_ sceneID: UUID?, _ on: Bool) {
        profile.recording.setRecording(sceneID, on)
    }

    /// "Main feed", or the name of the scene an output records.
    func recordingLabel(_ output: RecordingOutput) -> String {
        output.sceneID.map { profile.scene($0)?.name ?? "Deleted scene" } ?? "Main feed"
    }

    // MARK: Broadcasting

    /// Connects to the server the settings name, starting (or stopping) the
    /// built-in one as needed. `force` reconnects even if nothing changed.
    func connectBroadcast(force: Bool = false) {
        switch profile.broadcast.serverMode {
        case .local: localServer.run(with: localServerCredentials)
        case .remote: localServer.stop()
        }
        updateBroadcastConnection(force: force)
    }

    func saveLocalServerCredentials(_ credentials: LocalServerCredentials) {
        credentials.save(to: secrets)
        localServerCredentials = credentials
        connectBroadcast()
    }

    private func updateBroadcastConnection(force: Bool = false) {
        let settings = profile.broadcast
        let connection: BroadcastModel.Connection
        switch settings.serverMode {
        case .local:
            if let endpoint = localServer.state.endpoint {
                connection = .server(endpoint.url, token: endpoint.token)
            } else if settings.useMockServer {
                connection = .mock
            } else {
                connection = .offline(reason: localServer.state.problem)
            }
        case .remote:
            if let url = URL(string: settings.serverURL), url.scheme != nil {
                connection = .server(url, token: BroadcastModel.remoteServerToken(in: secrets))
            } else {
                connection = settings.useMockServer ? .mock : .offline(reason: nil)
            }
        }
        broadcast.connect(connection, force: force)
    }

    /// Whether Go Live rehearses: video goes to the server and its relays
    /// run, but nothing reaches the platforms. Off at each launch, so a
    /// forgotten rehearsal can't stand in for a real broadcast.
    var rehearse = false

    /// Starts sending video to the server, then asks it to go live on
    /// `destinationIDs` (or rehearse, per `rehearse`). The mock server only
    /// pretends, so nothing is sent.
    func goLive(_ destinationIDs: [String]) async {
        // X's API can't start a broadcast, so Live Studio's page does it.
        let onX = broadcast.service.mode == .server && !rehearse && broadcast.includes(.x, in: destinationIDs)
        if onX { broadcast.prepareXGoLive() }
        if broadcast.service.mode == .server {
            let size = profile.broadcast.stream.resolution.size(for: profile.output)
            await broadcast.uploadSlate(width: size.width, height: size.height, fps: profile.output.fps)
            guard await startUplink() else { return }
        }
        let settings = profile.broadcast
        let request = StartBroadcastRequest(destinationIDs: destinationIDs,
                                            title: settings.title.trimmingCharacters(in: .whitespaces),
                                            privacy: settings.privacy.rawValue,
                                            rehearsal: rehearse && broadcast.service.mode == .server)
        broadcast.thumbnailProblem = nil
        guard await broadcast.start(request) else {
            stopUplink()
            return
        }
        guard !request.rehearsal else { return }
        if onX {
            let title = request.title ?? ""
            Task { await broadcast.goLiveOnX(title: title, thumbnailPath: settings.thumbnailPath) }
            broadcast.popUpXChat()
        }
        if let path = settings.thumbnailPath, broadcast.includes(.youtube, in: destinationIDs) {
            await broadcast.setThumbnail(contentsOf: URL(filePath: path))
        }
    }

    func endBroadcast() async {
        broadcast.xGoLiveProblem = nil
        // Alongside stopping the server, so other platforms end right away.
        let endingOnX = broadcast.service.mode == .server && broadcast.isLive(on: .x)
            ? Task { await broadcast.endOnX() } : nil
        await broadcast.stop()
        stopUplink()
        await endingOnX?.value
    }

    /// Whether quitting leaves the broadcast running on the server without
    /// asking (quit by a signal or to relaunch). Viewers see the slate until
    /// the app is back.
    var quitKeepsBroadcast = false

    /// Whether the server is live, so quitting would leave viewers on the slate.
    var isLiveOnServer: Bool {
        broadcast.service.mode == .server && broadcast.status.live
    }

    /// Picks the stream back up when the server is live without video from
    /// this Mac, e.g. after Parallax restarted mid-broadcast.
    private func resumeUplinkIfNeeded() {
        guard isLiveOnServer, !broadcast.status.ingestActive, uplinkState == nil, !isResumingUplink else { return }
        isResumingUplink = true
        Task {
            await startUplink()
            isResumingUplink = false
        }
    }

    @ObservationIgnored private var isResumingUplink = false

    /// For when the server is live but this app isn't sending (e.g. it was
    /// restarted mid-broadcast).
    @discardableResult
    func startUplink() async -> Bool {
        guard let info = await broadcast.ingest() else { return false }
        guard let url = URL(string: info.srtURL) else {
            broadcast.connectionError = "The server sent a bad video address: \(info.srtURL)"
            return false
        }
        uplinkGeneration += 1
        let generation = uplinkGeneration
        uplinkState = .connecting
        engine.startStreaming(to: url, settings: profile.broadcast.stream, onState: { [weak self] state in
            Task { @MainActor in
                guard let self, self.uplinkGeneration == generation, self.uplinkState != nil else { return }
                self.uplinkState = state
                if state != .sending { self.uplinkStats = nil }
            }
        }, onStats: { [weak self] stats in
            Task { @MainActor in
                guard let self, self.uplinkGeneration == generation, self.uplinkState == .sending else { return }
                if let last = self.uplinkStats,
                   stats.droppedPackets > last.droppedPackets || stats.droppedFrames > last.droppedFrames {
                    self.uplinkDroppedAt = Date()
                }
                self.uplinkStats = stats
            }
        })
        engine.setRelayLag(ms: broadcast.relayLagMs, kbps: broadcast.slowestRelay?.bitrateKbps ?? 0)
        return true
    }

    func stopUplink() {
        uplinkGeneration += 1
        uplinkState = nil
        uplinkStats = nil
        uplinkDroppedAt = nil
        engine.stopStreaming()
    }

    /// How the stream is doing, from this Mac's connection to the server
    /// and the server's relays to the platforms.
    var streamHealth: StreamHealth {
        // Stay red for a few seconds after a drop, so it isn't missed.
        let dropping = uplinkDroppedAt.map { Date().timeIntervalSince($0) < 5 } ?? false
        return .of(uplinkStats, dropping: dropping, relayLagMs: broadcast.relayLagMs, relaysDown: broadcast.relaysDown)
    }

    // MARK: Chat

    func refreshChatOverlay() {
        // More than fit in most boxes; the feed draws what fits.
        let feed = broadcast.messages.suffix(30).map(overlayLine)
        let featured = broadcast.featuredMessage.map(overlayLine)
        engine.updateChat(feed: Array(feed), featured: featured)
    }

    /// The live scene's item showing `kind` (the chat feed or featured comment), if any.
    func chatItem(_ kind: VideoSourceKind) -> SceneItem? {
        programScene?.items.last { profile.videoSource($0.sourceID)?.kind == kind }
    }

    func isOnScreen(_ kind: VideoSourceKind) -> Bool { chatItem(kind)?.isVisible ?? false }

    /// Shows or hides chat on the stream. Hiding keeps the item, so turning
    /// it back on puts it where it was.
    func setOnScreen(_ kind: VideoSourceKind, _ on: Bool) {
        if let item = chatItem(kind) {
            updateItem(item.id, undo: on ? "Show Chat" : "Hide Chat") { $0.isVisible = on }
            selectedItemID = on ? item.id : (selectedItemID == item.id ? nil : selectedItemID)
        } else if on {
            let name = switch kind {
            case .chatFeed: "Chat Feed"
            case .emojiStorm: "Emoji Storm"
            default: "Featured Comment"
            }
            addVideoSource(kind: kind, name: name)
        }
    }

    /// Puts a chat message on the stream, big, in the live scene; or takes
    /// it down if it's up.
    func toggleFeatured(_ id: String) {
        guard broadcast.featuredMessageID != id || !isOnScreen(.featuredChat) else { return broadcast.feature(nil) }
        if !isOnScreen(.featuredChat) {
            // Leave whatever's selected in the preview alone: this is a click in chat.
            let selected = selectedItemID
            setOnScreen(.featuredChat, true)
            selectedItemID = selected
        }
        broadcast.feature(id)
    }

    /// Moves the chat feed to a preset spot, adding it first if needed.
    func placeChat(_ placement: ChatPlacement) {
        edit("Place Chat") {
            if chatItem(.chatFeed) == nil { addVideoSourceWithoutUndo(kind: .chatFeed, name: "Chat Feed") }
            guard let id = chatItem(.chatFeed)?.id else { return }
            updateScene(profile.programSceneID) { scene in
                guard let i = scene.items.firstIndex(where: { $0.id == id }) else { return }
                scene.items[i].frame = placement.rect
                scene.items[i].isVisible = true
            }
            selectedItemID = id
        }
    }

    private func overlayLine(_ message: ChatMessage) -> ChatOverlayLine {
        ChatOverlayLine(id: message.id, author: message.author.displayName, text: message.text, logo: message.platform.logo)
    }
}

extension Platform {
    var logo: PlatformLogo {
        switch self {
        case .youtube: .youtube
        case .x: .x
        case .twitch: .twitch
        case .custom: .other(accent)
        }
    }
}

extension VideoSourceKind {
    /// Kinds where adding twice creates a second source rather than reusing one.
    var allowsDuplicates: Bool {
        switch self {
        case .color, .image: true
        default: false
        }
    }
}

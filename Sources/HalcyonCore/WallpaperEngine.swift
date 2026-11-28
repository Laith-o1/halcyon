import AppKit
import Metal

/// Owns one desktop window + runtime per display, routes input, and applies the power policy.
@MainActor
public final class WallpaperEngine {
    public let device: MTLDevice
    public let registry: WallpaperRegistry
    public var policy = PowerPolicy() { didSet { updateFps() } }
    public var userPaused = false { didSet { updateFps() } }
    /// React to system audio (wallpapers that list "audio" in `interactive`). User preference.
    public var musicReactive = true { didSet { updateAudio() } }
    public var audioStatus: String? { audio.isRunning ? nil : audio.lastError }
    private let audio = AudioMonitor()

    /// Benchmarks only: render as if the desktop were visible and the Mac plugged in.
    public var forceVisible = false { didSet { updateFps() } }
    public private(set) var currentPack: WallpaperPack?
    public private(set) var lastError: String?
    /// Last fps applied per display, for the status menu and tests.
    public private(set) var appliedFps: [CGDirectDisplayID: Int] = [:]
    public var onStatusChange: (@MainActor () -> Void)?

    private var windows: [CGDirectDisplayID: DesktopWindow] = [:]
    private var runtimes: [CGDirectDisplayID: WallpaperRuntime] = [:]
    private var windowPacks: [CGDirectDisplayID: WallpaperPack] = [:]
    /// Per-display overrides; displays without one show `currentPack`.
    public var assignments = DisplayAssignments() { didSet { if oldValue != assignments { rebuildWindows() } } }
    private var occlusionTokens: [NSObjectProtocol] = []
    private var screenToken: NSObjectProtocol?
    private let power = PowerMonitor()
    private lazy var input = InputBridge { [weak self] screen, event in self?.route(event, to: screen) }
    private var lastInteraction: Double?
    private var boostTimer: Timer?
    private var settings: [String: [String: Double]] = [:]

    public init(registry: WallpaperRegistry) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw PackError.invalid("Metal is not available") }
        self.device = device
        self.registry = registry
    }

    public func start() {
        audio.onUpdate = { [weak self] level, beat in
            guard let self else { return }
            for (id, rt) in self.runtimes where self.windowPacks[id]?.manifest.interactive.contains("audio") == true {
                rt.setAudio(level: level, beat: beat)
            }
        }
        power.onChange = { [weak self] _ in self?.updateFps() }
        power.start()
        input.start()
        screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.rebuildWindows() } }
    }

    public func show(_ pack: WallpaperPack) {
        currentPack = pack
        rebuildWindows()
    }

    /// The pack a given display is showing (its override, else the main choice).
    public func pack(on screen: NSScreen) -> WallpaperPack? {
        let id = assignments.packID(forDisplay: screen.displayUUID, default: currentPack?.id)
        return id.flatMap(registry.pack(id:)) ?? currentPack
    }

    public func setSetting(_ key: String, _ value: Double) {
        guard let pack = currentPack else { return }
        settings[pack.id, default: [:]][key] = value
        for (id, runtime) in runtimes where windowPacks[id]?.id == pack.id {
            runtime.apply(settings: settings[pack.id] ?? [:])
        }
    }

    public func settingsValues(for pack: WallpaperPack) -> [String: Double] { settings[pack.id] ?? [:] }
    public func loadSettings(_ values: [String: [String: Double]]) { settings = values }
    public var allSettings: [String: [String: Double]] { settings }

    public func stop() {
        audio.stop()
        tearDown()
        input.stop()
        power.stop()
        if let screenToken { NotificationCenter.default.removeObserver(screenToken) }
    }

    // MARK: - Windows

    private func tearDown() {
        occlusionTokens.forEach(NotificationCenter.default.removeObserver)
        occlusionTokens.removeAll()
        runtimes.values.forEach { $0.detach() }
        runtimes.removeAll()
        windowPacks.removeAll()
        windows.values.forEach { $0.setFps(0); $0.orderOut(nil); $0.close() }
        windows.removeAll()
        appliedFps.removeAll()
    }

    private func rebuildWindows() {
        tearDown()
        lastError = nil
        guard currentPack != nil else { onStatusChange?(); return }
        var hover = false
        for screen in NSScreen.screens {
            guard let pack = pack(on: screen) else { continue }
            hover = hover || pack.manifest.interactive.contains("hover")
            let window = DesktopWindow(screen: screen, device: device, renderScale: pack.manifest.renderScale)
            do {
                let runtime = try RuntimeFactory.shared.makeRuntime(for: pack, device: device)
                try runtime.attach(to: window.metalView)
                runtime.apply(settings: settings[pack.id] ?? [:])
                runtimes[window.screenID] = runtime
                windowPacks[window.screenID] = pack
            } catch {
                lastError = "\(pack.manifest.name): \(error)"
                NSLog("Halcyon: failed to start %@: %@", pack.id, "\(error)")
                continue
            }
            windows[window.screenID] = window
            window.orderBack(nil)
            occlusionTokens.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.updateFps() } })
        }
        input.trackHover = hover
        updateFps()
    }

    // MARK: - Input & power

    private func route(_ event: DesktopInputEvent, to screen: NSScreen) {
        guard let runtime = runtimes[screen.displayID] else { return }
        if case .click = event {
            lastInteraction = ProcessInfo.processInfo.systemUptime
            updateFps()
            // Drop back from the interaction boost when it expires.
            boostTimer?.invalidate()
            boostTimer = Timer.scheduledTimer(withTimeInterval: policy.interactionBoostSeconds + 0.1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFps() }
            }
        }
        runtime.handle(event)
    }

    public func updateFps() {
        var s = power.state
        s.userPaused = userPaused
        s.secondsSinceInteraction = lastInteraction.map { ProcessInfo.processInfo.systemUptime - $0 }
        for (id, window) in windows {
            let base = windowPacks[id]?.manifest.defaultFps ?? 30
            s.wallpaperVisible = forceVisible || window.isVisibleOnScreen
            if forceVisible { s.onBattery = false; s.lowPowerMode = false; s.screenLocked = false; s.displayAsleep = false }
            let fps = policy.targetFps(for: s, manifestDefault: base)
            if appliedFps[id] != fps {
                if Self.debug { NSLog("Halcyon: display %u -> %d fps (visible=%d battery=%d lpm=%d locked=%d)", id, fps,
                                      s.wallpaperVisible ? 1 : 0, s.onBattery ? 1 : 0, s.lowPowerMode ? 1 : 0, s.screenLocked ? 1 : 0) }
                window.setFps(fps)
                runtimes[id]?.setFrameBudget(fps)
                appliedFps[id] = fps
            }
        }
        updateAudio()
        onStatusChange?()
    }

    /// Run the system-audio tap only while a music-reactive wallpaper is actually drawing.
    private func updateAudio() {
        let wanted = musicReactive && AudioMonitor.isSupported && windowPacks.contains { id, pack in
            pack.manifest.interactive.contains("audio") && (appliedFps[id] ?? 0) > 0
        }
        if wanted, !audio.isRunning { audio.start() }
        if !wanted, audio.isRunning {
            audio.stop()
            for rt in runtimes.values { rt.setAudio(level: 0, beat: false) }
        }
    }

    public var powerState: PowerState { power.state }

    /// Set HALCYON_DEBUG=1 to log every frame-rate decision.
    static let debug = ProcessInfo.processInfo.environment["HALCYON_DEBUG"] == "1"
}

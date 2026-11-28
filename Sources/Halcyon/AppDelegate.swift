import AppKit
import HalcyonCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var engine: WallpaperEngine!
    private let registry = WallpaperRegistry()
    private let lockScreen = LockScreenController()
    private lazy var gallery = GalleryWindowController(registry: registry)
    private let defaults = UserDefaults.standard

    private enum Key {
        static let wallpaper = "selectedWallpaper"
        static let batteryMode = "batteryMode"
        static let settings = "wallpaperSettings"
        static let displays = "displayAssignments"
        static let launchedBefore = "launchedBefore"
        static let lastUpdateCheck = "lastUpdateCheck"
        static let autoUpdateCheck = "autoUpdateCheck"
        static let musicReactive = "musicReactive"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--packs"), i + 1 < args.count {
            registry.extraFolders.append(URL(fileURLWithPath: args[i + 1], isDirectory: true))
        }
        // Packs shipped inside Halcyon.app (Contents/Resources/Wallpapers).
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Wallpapers", isDirectory: true),
           FileManager.default.fileExists(atPath: bundled.path) {
            registry.extraFolders.insert(bundled, at: 0)
        }
        BuiltInWallpapers.register(in: registry)
        registry.reload()

        // Dev: --snapshot out.png [--wallpaper id] [--size 1728x1117] [--click 0.5,0.5,1.5]
        // Dev: --audio-probe [seconds] prints what the music tap hears (play some music first).
        if let i = args.firstIndex(of: "--audio-probe") {
            let secs = (i + 1 < args.count ? Double(args[i + 1]) : nil) ?? 8
            let mon = AudioMonitor()
            var beats = 0, peak: Float = 0
            mon.onUpdate = { level, beat in
                peak = max(peak, level); if beat { beats += 1 }
                print(String(format: "level %.2f %@", level, beat ? "● beat" : ""))
            }
            setvbuf(stdout, nil, _IOLBF, 0)
            mon.start()
            if let e = mon.lastError { print("audio tap failed: \(e)"); exit(1) }
            print("listening for \(Int(secs)) s…")
            Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { _ in
                print(String(format: "done: peak level %.2f, %d beats", peak, beats)); mon.stop(); exit(0)
            }
            return
        }
        if let i = args.firstIndex(of: "--gpu-bench") {
            let n = (i + 1 < args.count ? Int(args[i + 1]) : nil) ?? 40
            GPUBench.run(registry: registry, frames: n); exit(0)
        }
        if let out = LockScreenCommands.arg(args, "--export-loop") {
            exit(LockScreenCommands.exportLoop(registry: registry, args: args, output: out))
        }
        if let verb = LockScreenCommands.arg(args, "--lockscreen") {
            exit(LockScreenCommands.lockscreen(args: args, verb: verb))
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            Snapshot.run(registry: registry, args: args, output: args[i + 1])
            exit(0)
        }

        do {
            engine = try WallpaperEngine(registry: registry)
        } catch {
            let alert = NSAlert(); alert.messageText = "Halcyon can't start"; alert.informativeText = "\(error)"
            alert.runModal(); NSApp.terminate(nil); return
        }
        if let raw = defaults.string(forKey: Key.batteryMode), let mode = BatteryMode(rawValue: raw) {
            engine.policy.batteryMode = mode
        }
        if let data = defaults.data(forKey: Key.settings),
           let saved = try? JSONDecoder().decode([String: [String: Double]].self, from: data) {
            engine.loadSettings(saved)
        }
        if let data = defaults.data(forKey: Key.displays),
           var saved = try? JSONDecoder().decode(DisplayAssignments.self, from: data) {
            saved.prune(validIDs: Set(registry.packs.map(\.id)))
            engine.assignments = saved
        }
        engine.musicReactive = defaults.object(forKey: Key.musicReactive) as? Bool ?? true
        engine.onStatusChange = { [weak self] in self?.refreshIcon() }
        lockScreen.onChange = { [weak self] in self?.statusItem?.menu?.update() }
        lockScreen.startGuard()
        engine.start()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshIcon()

        var wanted = defaults.string(forKey: Key.wallpaper)
        if let i = args.firstIndex(of: "--wallpaper"), i + 1 < args.count { wanted = args[i + 1] }
        if let pack = wanted.flatMap(registry.pack(id:)) ?? registry.packs.first {
            select(pack)
        }
        if args.contains("--gallery") { openGallery() }

        // First run: show what Halcyon is instead of a silent menu-bar icon.
        if !defaults.bool(forKey: Key.launchedBefore), !args.contains("--bench") {
            defaults.set(true, forKey: Key.launchedBefore)
            openGallery()
        }
        // Weekly update check (only from the installed app, never during dev runs).
        if Bundle.main.bundleURL.pathExtension == "app", defaults.object(forKey: Key.autoUpdateCheck) as? Bool ?? true {
            let last = defaults.object(forKey: Key.lastUpdateCheck) as? Date ?? .distantPast
            if Date().timeIntervalSince(last) > 7 * 86400 { checkForUpdates(userInitiated: false) }
        }
        if let secs = LockScreenCommands.arg(args, "--bench").flatMap(Double.init) { Bench.run(engine: engine, seconds: secs) }
    }

    func applicationWillTerminate(_ notification: Notification) { engine?.stop() }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let header = NSMenuItem(title: "Halcyon", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let galleryItem = NSMenuItem(title: "Gallery…", action: #selector(openGallery), keyEquivalent: "g")
        galleryItem.target = self
        menu.addItem(galleryItem)
        menu.addItem(.separator())

        for pack in registry.packs {
            let item = NSMenuItem(title: pack.manifest.name, action: #selector(pickWallpaper(_:)), keyEquivalent: "")
            item.representedObject = pack.id
            item.state = engine.currentPack?.id == pack.id ? .on : .off
            item.target = self
            menu.addItem(item)
        }
        if !registry.loadErrors.isEmpty {
            let bad = NSMenuItem(title: "\(registry.loadErrors.count) pack(s) failed to load", action: nil, keyEquivalent: "")
            bad.toolTip = registry.loadErrors.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
            bad.isEnabled = false
            menu.addItem(bad)
        }
        if let err = engine.lastError {
            let e = NSMenuItem(title: "⚠︎ \(err)", action: nil, keyEquivalent: ""); e.isEnabled = false
            menu.addItem(e)
        }

        if NSScreen.screens.count > 1 {
            let displays = NSMenuItem(title: "Displays", action: nil, keyEquivalent: "")
            let dm = NSMenu()
            for screen in NSScreen.screens {
                guard let uuid = screen.displayUUID else { continue }
                let item = NSMenuItem(title: screen.localizedName, action: nil, keyEquivalent: "")
                let sub = NSMenu()
                let override = engine.assignments.overrides[uuid]
                let same = NSMenuItem(title: "Same as Main Choice", action: #selector(pickDisplayWallpaper(_:)), keyEquivalent: "")
                same.representedObject = [uuid, ""]
                same.state = override == nil ? .on : .off
                same.target = self
                sub.addItem(same)
                sub.addItem(.separator())
                for pack in registry.packs {
                    let i = NSMenuItem(title: pack.manifest.name, action: #selector(pickDisplayWallpaper(_:)), keyEquivalent: "")
                    i.representedObject = [uuid, pack.id]
                    i.state = override == pack.id ? .on : .off
                    i.target = self
                    sub.addItem(i)
                }
                item.submenu = sub
                dm.addItem(item)
            }
            displays.submenu = dm
            menu.addItem(.separator())
            menu.addItem(displays)
        }

        if let pack = engine.currentPack, !pack.manifest.settings.isEmpty {
            menu.addItem(.separator())
            let values = engine.settingsValues(for: pack)
            for spec in pack.manifest.settings {
                menu.addItem(SettingMenuItem.make(spec: spec, value: values[spec.key] ?? spec.defaultValue) { [weak self] v in
                    self?.engine.setSetting(spec.key, v)
                    self?.saveSettings()
                })
            }
        }

        menu.addItem(.separator())
        let pause = NSMenuItem(title: engine.userPaused ? "Resume" : "Pause", action: #selector(togglePause), keyEquivalent: "p")
        pause.target = self
        menu.addItem(pause)

        let music = NSMenuItem(title: "React to Music", action: #selector(toggleMusic), keyEquivalent: "")
        music.target = self
        music.state = engine.musicReactive ? .on : .off
        if !AudioMonitor.isSupported { music.isEnabled = false; music.toolTip = "Needs macOS 14.2 or newer" }
        else if let err = engine.audioStatus, engine.musicReactive {
            music.toolTip = "Couldn't listen to system audio: \(err). Allow Halcyon under System Settings › Privacy & Security › Screen & System Audio Recording."
        }
        menu.addItem(music)

        let battery = NSMenuItem(title: "On Battery", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (mode, title) in [(BatteryMode.pause, "Pause (best battery)"), (.reduced, "Slow down (15 fps)"), (.full, "Keep full speed")] {
            let i = NSMenuItem(title: title, action: #selector(pickBatteryMode(_:)), keyEquivalent: "")
            i.representedObject = mode.rawValue
            i.state = engine.policy.batteryMode == mode ? .on : .off
            i.target = self
            sub.addItem(i)
        }
        battery.submenu = sub
        menu.addItem(battery)

        let lock = NSMenuItem(title: "Lock Screen", action: nil, keyEquivalent: "")
        let lockMenu = NSMenu()
        let lockStatus = NSMenuItem(title: lockScreen.statusText(), action: nil, keyEquivalent: "")
        lockStatus.isEnabled = false
        lockMenu.addItem(lockStatus)
        if let pack = engine.currentPack {
            let use = NSMenuItem(title: "Use “\(pack.manifest.name)” on Lock Screen…", action: #selector(useOnLockScreen), keyEquivalent: "")
            use.target = self
            if case .exporting = lockScreen.state { use.isEnabled = false }
            lockMenu.addItem(use)
        }
        let restore = NSMenuItem(title: "Restore Apple Aerial", action: #selector(restoreAerial), keyEquivalent: "")
        restore.target = self
        restore.isEnabled = lockScreen.installed != nil
        lockMenu.addItem(restore)
        let settings = NSMenuItem(title: "Open Wallpaper Settings", action: #selector(openWallpaperSettings), keyEquivalent: "")
        settings.target = self
        lockMenu.addItem(settings)
        lock.submenu = lockMenu
        menu.addItem(lock)

        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        menu.addItem(.separator())
        let login = NSMenuItem(title: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : .off
        login.isEnabled = LoginItem.isAvailable
        if !LoginItem.isAvailable { login.toolTip = "Run Halcyon.app (scripts/make-app.sh) to enable this" }
        menu.addItem(login)
        let reveal = NSMenuItem(title: "Open Wallpapers Folder", action: #selector(openFolder), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        let reload = NSMenuItem(title: "Reload Wallpapers", action: #selector(reloadPacks), keyEquivalent: "r")
        reload.target = self
        menu.addItem(reload)
        let updates = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdatesClicked), keyEquivalent: "")
        updates.target = self
        menu.addItem(updates)
        let about = NSMenuItem(title: "About Halcyon \(Self.version)", action: #selector(openProjectPage), keyEquivalent: "")
        about.target = self
        menu.addItem(about)
        menu.addItem(NSMenuItem(title: "Quit Halcyon", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func statusLine() -> String {
        let s = engine.powerState
        let fps = engine.appliedFps.values.max() ?? 0
        var parts = [fps == 0 ? "Paused" : "\(fps) fps"]
        if s.onBattery { parts.append("battery") }
        if s.lowPowerMode { parts.append("low power") }
        if s.thermal >= .serious { parts.append("hot") }
        return parts.joined(separator: " · ")
    }

    private func refreshIcon() {
        guard let button = statusItem?.button else { return }
        let paused = (engine?.appliedFps.values.max() ?? 0) == 0
        button.image = NSImage(systemSymbolName: paused ? "drop" : "drop.fill", accessibilityDescription: "Halcyon")
    }

    // MARK: - Actions

    private func select(_ pack: WallpaperPack) {
        engine.show(pack)
        defaults.set(pack.id, forKey: Key.wallpaper)
    }

    @objc private func pickWallpaper(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let pack = registry.pack(id: id) else { return }
        select(pack)
    }

    @objc private func togglePause() { engine.userPaused.toggle() }

    @objc private func toggleMusic() {
        engine.musicReactive.toggle()
        defaults.set(engine.musicReactive, forKey: Key.musicReactive)
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    @objc private func openProjectPage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/Laith-o1/halcyon")!)
    }

    @objc private func checkForUpdatesClicked() { checkForUpdates(userInitiated: true) }

    private func checkForUpdates(userInitiated: Bool) {
        defaults.set(Date(), forKey: Key.lastUpdateCheck)
        UpdateChecker.check(currentVersion: Self.version) { release in
            MainActor.assumeIsolated {
                let a = NSAlert()
                if let release {
                    a.messageText = "Halcyon \(release.version) is available"
                    a.informativeText = "You have \(Self.version). Update by running the installer again:\n\ncurl -fsSL https://raw.githubusercontent.com/Laith-o1/halcyon/main/scripts/install.sh | sh\n\nor download it from the release page."
                    a.addButton(withTitle: "Open Release Page")
                    a.addButton(withTitle: "Later")
                    NSApp.activate(ignoringOtherApps: true)
                    if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.url) }
                } else if userInitiated {
                    a.messageText = "Halcyon is up to date"
                    a.informativeText = "Version \(Self.version). (If you're offline, this check couldn't reach GitHub.)"
                    NSApp.activate(ignoringOtherApps: true)
                    a.runModal()
                }
            }
        }
    }

    @objc private func pickDisplayWallpaper(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        engine.assignments.set(pair[1].isEmpty ? nil : pair[1], forDisplay: pair[0])
        if let data = try? JSONEncoder().encode(engine.assignments) { defaults.set(data, forKey: Key.displays) }
    }

    @objc private func toggleLoginItem() {
        do { try LoginItem.setEnabled(!LoginItem.isEnabled) }
        catch {
            let a = NSAlert(); a.messageText = "Couldn't change Start at Login"; a.informativeText = "\(error.localizedDescription)"
            a.runModal()
        }
    }

    @objc private func openGallery() {
        gallery.model.onSelect = { [weak self] pack in self?.select(pack) }
        gallery.show(selected: engine.currentPack?.id)
    }

    @objc private func useOnLockScreen() {
        if let pack = engine.currentPack { lockScreen.useOnLockScreen(pack) }
    }
    @objc private func restoreAerial() { lockScreen.restore() }
    @objc private func openWallpaperSettings() { LockScreenController.openWallpaperSettings() }

    @objc private func pickBatteryMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = BatteryMode(rawValue: raw) else { return }
        engine.policy.batteryMode = mode
        defaults.set(raw, forKey: Key.batteryMode)
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: WallpaperRegistry.defaultUserFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(WallpaperRegistry.defaultUserFolder)
    }

    @objc private func reloadPacks() {
        registry.reload()
        if let id = engine.currentPack?.id, let pack = registry.pack(id: id) { engine.show(pack) }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(engine.allSettings) { defaults.set(data, forKey: Key.settings) }
    }
}

/// A menu row with a label and a slider or checkbox, generated from a pack's settings schema.
@MainActor
enum SettingMenuItem {
    static func make(spec: SettingSpec, value: Double, onChange: @escaping @MainActor (Double) -> Void) -> NSMenuItem {
        let item = NSMenuItem()
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        let label = NSTextField(labelWithString: spec.label)
        label.font = .menuFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 18, y: 24, width: 210, height: 16)
        view.addSubview(label)
        let control: NSControl
        switch spec.kind {
        case .toggle:
            let box = ActionCheckbox(title: "", onChange: onChange)
            box.state = value >= 0.5 ? .on : .off
            control = box
        case .slider, .color:
            control = ActionSlider(value: value, min: spec.min ?? 0, max: spec.max ?? 1, onChange: onChange)
        }
        control.frame = NSRect(x: 16, y: 2, width: 210, height: 22)
        view.addSubview(control)
        item.view = view
        return item
    }
}

final class ActionSlider: NSSlider {
    private let onChange: @MainActor (Double) -> Void
    init(value: Double, min: Double, max: Double, onChange: @escaping @MainActor (Double) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        minValue = min; maxValue = max; doubleValue = value
        isContinuous = true
        target = self; action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { onChange(doubleValue) }
}

final class ActionCheckbox: NSButton {
    private let onChange: @MainActor (Double) -> Void
    init(title: String, onChange: @escaping @MainActor (Double) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        setButtonType(.switch); self.title = title
        target = self; action = #selector(changed)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func changed() { onChange(state == .on ? 1 : 0) }
}

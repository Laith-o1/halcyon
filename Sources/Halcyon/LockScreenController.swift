import AppKit
import HalcyonCore

/// Menu-driven lock-screen flow: export the current wallpaper to a loop in a child process
/// (keeps the menu responsive), then swap it into a downloaded Aerial. Always reversible.
@MainActor
final class LockScreenController {
    enum State: Equatable { case idle, exporting(Int), failed(String) }

    private(set) var state: State = .idle
    private let aerial = LockScreenAerial()
    private var process: Process?
    var onChange: (() -> Void)?
    private var watcher: DispatchSourceFileSystemObject?

    /// Re-apply our loop if macOS replaced it (checked at launch and whenever the Aerial
    /// videos folder changes).
    func startGuard() {
        check()
        let dir = aerial.store.appendingPathComponent("videos")
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in
            // Let a download finish writing before comparing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { MainActor.assumeIsolated { self?.check() } }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func check() {
        do {
            if try aerial.reapplyIfReplaced() {
                NSLog("Halcyon: macOS replaced the lock-screen loop; re-applied it")
                onChange?()
            }
        } catch { NSLog("Halcyon: lock-screen guard failed: %@", "\(error)") }
    }

    static var loopsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halcyon/Loops", isDirectory: true)
    }

    /// The Aerial currently carrying a Halcyon loop, if any.
    var installed: LockScreenAerial.Aerial? { (try? aerial.downloaded())?.first { $0.isHalcyon } }

    func statusText() -> String {
        switch state {
        case .exporting(let p): return "Recording loop… \(p)%"
        case .failed(let m): return "⚠︎ \(m)"
        case .idle:
            if let a = installed { return "On lock screen via “\(a.name)” Aerial" }
            return "Not on lock screen"
        }
    }

    func useOnLockScreen(_ pack: WallpaperPack) {
        guard process == nil else { return }
        let target: LockScreenAerial.Aerial
        do {
            guard let t = try installed ?? aerial.downloaded().first else {
                alert("No Aerial downloaded yet",
                      "Open System Settings › Wallpaper, choose any Aerial once so macOS downloads it, then try again.")
                return
            }
            target = t
        } catch {
            alert("Can't read the Aerial catalog", "\(error)"); return
        }

        let confirm = NSAlert()
        confirm.messageText = "Show “\(pack.manifest.name)” on the lock screen?"
        confirm.informativeText = """
        Halcyon will record a 30-second loop and play it in place of Apple's “\(target.name)” Aerial. \
        The original video is kept and “Restore Apple Aerial” puts it back.

        Afterwards, select “\(target.name)” in System Settings › Wallpaper. The lock screen shows a loop, not the interactive wallpaper.
        """
        confirm.addButton(withTitle: "Record & Use")
        confirm.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        // Video packs already are loops.
        if pack.manifest.type == .video, let folder = pack.folder {
            install(folder.appendingPathComponent(pack.manifest.entry), into: target)
            return
        }
        try? FileManager.default.createDirectory(at: Self.loopsFolder, withIntermediateDirectories: true)
        let out = Self.loopsFolder.appendingPathComponent("\(pack.id).mov")
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        let h = 2160.0, w = (h * screen.width / screen.height).rounded() / 2 * 2

        let p = Process()
        p.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        var args = ["--export-loop", out.path, "--wallpaper", pack.id, "--size", "\(Int(w))x\(Int(h))", "--seconds", "30"]
        if let i = CommandLine.arguments.firstIndex(of: "--packs"), i + 1 < CommandLine.arguments.count {
            args += ["--packs", CommandLine.arguments[i + 1]]
        }
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            let pcts = text.split(whereSeparator: \.isNewline).compactMap { Int($0.trimmingCharacters(in: .whitespaces).dropLast()) }
            if let last = pcts.last {
                DispatchQueue.main.async { self?.state = .exporting(last); self?.onChange?() }
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self else { return }
                pipe.fileHandleForReading.readabilityHandler = nil
                self.process = nil
                if proc.terminationStatus == 0 {
                    self.install(out, into: target)
                } else {
                    self.state = .failed("Recording failed (\(proc.terminationStatus))"); self.onChange?()
                }
            }
        }
        do {
            try p.run()
            process = p
            state = .exporting(0)
        } catch {
            state = .failed("Couldn't start recording: \(error.localizedDescription)")
        }
        onChange?()
    }

    private func install(_ loop: URL, into target: LockScreenAerial.Aerial) {
        do {
            try aerial.install(loop: loop, asAerial: target.id)
            state = .idle
            onChange?()
            let done = NSAlert()
            done.messageText = "Ready for the lock screen"
            done.informativeText = "Select “\(target.name)” in System Settings › Wallpaper (once), then lock your Mac to see it."
            done.addButton(withTitle: "Open Wallpaper Settings")
            done.addButton(withTitle: "Done")
            NSApp.activate(ignoringOtherApps: true)
            if done.runModal() == .alertFirstButtonReturn { Self.openWallpaperSettings() }
        } catch {
            state = .failed("Install failed: \(error)")
            onChange?()
        }
    }

    func restore() {
        do {
            let r = try aerial.restoreAll()
            state = .idle
            alert(r.isEmpty ? "Nothing to restore" : "Apple Aerial restored",
                  r.isEmpty ? "No Aerial is currently replaced by Halcyon." : "The original Aerial video is back.")
        } catch {
            alert("Restore failed", "\(error)")
        }
        onChange?()
    }

    static func openWallpaperSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

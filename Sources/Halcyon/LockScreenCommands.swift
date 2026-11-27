import AppKit
import HalcyonCore

/// CLI:
///   --export-loop out.mov --wallpaper koi-pond [--size 3840x2160] [--seconds 30] [--fps 30]
///   --lockscreen status
///   --lockscreen install <loop.mov> [--aerial <ID>]     (default: first downloaded Aerial)
///   --lockscreen restore [--aerial <ID>]                (default: all)
@MainActor
enum LockScreenCommands {
    static func arg(_ args: [String], _ name: String) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func exportLoop(registry: WallpaperRegistry, args: [String], output: String) -> Int32 {
        let id = arg(args, "--wallpaper") ?? "koi-pond"
        guard let pack = registry.pack(id: id), let device = MTLCreateSystemDefaultDevice() else {
            print("unknown wallpaper '\(id)'"); return 1
        }
        var o = LoopExporter.Options()
        if let s = arg(args, "--size") {
            let d = s.split(separator: "x").compactMap { Double($0) }
            if d.count == 2 { o.size = CGSize(width: d[0], height: d[1]) }
        }
        if let s = arg(args, "--seconds").flatMap(Double.init) { o.seconds = s }
        if let f = arg(args, "--fps").flatMap(Int.init) { o.fps = f }
        setvbuf(stdout, nil, _IOLBF, 0)                   // progress lines reach a pipe immediately
        RuntimeFactory.shared.sceneSeed = 2026            // identical A/B instances for the crossfade
        let start = Date()
        var lastPct = -1
        do {
            try LoopExporter.export(make: { try RuntimeFactory.shared.makeRuntime(for: pack, device: device) },
                                    to: URL(fileURLWithPath: output), options: o) { p in
                let pct = Int(p * 100)
                if pct % 10 == 0, pct != lastPct { lastPct = pct; print("  \(pct)%") }
            }
            print(String(format: "wrote %@ in %.1fs", output, Date().timeIntervalSince(start)))
            return 0
        } catch {
            print("export failed: \(error)"); return 1
        }
    }

    static func lockscreen(args: [String], verb: String) -> Int32 {
        let ls = LockScreenAerial()
        do {
            switch verb {
            case "status":
                let list = try ls.downloaded()
                if list.isEmpty { print("No Aerials downloaded. Pick one in System Settings > Wallpaper first.") }
                for a in list { print("\(a.id)  \(a.name)\(a.isHalcyon ? "  [Halcyon loop installed, original backed up]" : "")") }
            case "install":
                guard let loop = arg(args, "install") else { print("usage: --lockscreen install <loop.mov>"); return 1 }
                let id = try arg(args, "--aerial") ?? ls.downloaded().first?.id
                guard let id else { print("No downloaded Aerial to replace."); return 1 }
                try ls.install(loop: URL(fileURLWithPath: loop), asAerial: id)
                print("Installed \(loop) as Aerial \(id). Original backed up in \(ls.backups.path)")
                print("Select that Aerial in System Settings > Wallpaper (and 'Show on all Spaces'), then lock the screen.")
            case "restore":
                if let id = arg(args, "--aerial") { try ls.restore(aerial: id); print("Restored \(id)") }
                else { let r = try ls.restoreAll(); print(r.isEmpty ? "Nothing to restore." : "Restored: \(r.joined(separator: ", "))") }
            default:
                print("usage: --lockscreen status|install <loop.mov>|restore"); return 1
            }
            return 0
        } catch {
            print("lockscreen \(verb) failed: \(error)"); return 1
        }
    }
}

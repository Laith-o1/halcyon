import AppKit
import HalcyonCore

/// `--snapshot` dev mode: render one frame of a wallpaper to a PNG without touching the desktop.
@MainActor
enum Snapshot {
    static func run(registry: WallpaperRegistry, args: [String], output: String) {
        func arg(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        let id = arg("--wallpaper") ?? registry.packs.first?.id ?? ""
        let dims = (arg("--size") ?? "1728x1117").split(separator: "x").compactMap { Double($0) }
        let size = CGSize(width: dims.first ?? 1728, height: dims.count > 1 ? dims[1] : 1117)
        // --click x,y,secondsAgo (normalized, top-left origin)
        var clicks: [(SIMD2<Float>, Double)] = []
        if let c = arg("--click") {
            let v = c.split(separator: ",").compactMap { Double($0) }
            if v.count == 3 { clicks.append((SIMD2(Float(v[0]), Float(v[1])), v[2])) }
        }
        guard let pack = registry.pack(id: id), let device = MTLCreateSystemDefaultDevice() else {
            FileHandle.standardError.write(Data("unknown wallpaper '\(id)'\n".utf8)); exit(1)
        }
        do {
            let runtime = try RuntimeFactory.shared.makeRuntime(for: pack, device: device)
            if let tod = arg("--tod").flatMap(Float.init), let shader = runtime as? ShaderRuntime { shader.timeOfDayOverride = tod }
            let image = try runtime.renderStill(size: size, time: 20, clicks: clicks)
            try OffscreenRenderer.writePNG(image, to: URL(fileURLWithPath: output))
            print("wrote \(output)")
        } catch {
            FileHandle.standardError.write(Data("snapshot failed: \(error)\n".utf8)); exit(1)
        }
    }
}

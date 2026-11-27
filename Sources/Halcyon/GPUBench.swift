import AppKit
import HalcyonCore

/// `--gpu-bench [frames]`: exact GPU cost per frame for every wallpaper, measured with Metal
/// command-buffer timestamps at the main display's real drawable size. Unaffected by other apps.
@MainActor
enum GPUBench {
    static func run(registry: WallpaperRegistry, frames: Int) {
        guard let device = MTLCreateSystemDefaultDevice() else { print("no Metal"); return }
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        print("Display \(Int(screen.width))x\(Int(screen.height)) pt · GPU ms per frame → busy % at the pack's fps")
        for pack in registry.packs where pack.manifest.type == .shader || pack.manifest.type == .scene {
            let scale = pack.manifest.renderScale
            let size = CGSize(width: (screen.width * scale).rounded(), height: (screen.height * scale).rounded())
            do {
                RuntimeFactory.shared.sceneSeed = 1
                let rt = try RuntimeFactory.shared.makeRuntime(for: pack, device: device)
                var total = 0.0
                for i in 0..<frames {
                    _ = try rt.renderFrame(size: size, time: Double(i) / 30, dt: 1.0 / 30)
                    if i >= 3 { total += OffscreenRenderer.lastGPUTime }      // skip warm-up
                }
                let ms = total / Double(max(frames - 3, 1)) * 1000
                let busy = ms * Double(pack.manifest.defaultFps) / 10
                let name = pack.id.padding(toLength: 16, withPad: " ", startingAt: 0)
                print("  " + name + String(format: "%5.2f ms/frame @ %4d×%-4d %2d fps → %4.1f%% GPU busy",
                                           ms, Int(size.width), Int(size.height), pack.manifest.defaultFps, busy))
            } catch { print("  \(pack.id): \(error)") }
        }
    }
}

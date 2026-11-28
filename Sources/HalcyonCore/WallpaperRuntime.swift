import AppKit
import Metal
import MetalKit

/// Input delivered to a wallpaper, in the wallpaper's own coordinates:
/// `point` is normalized 0…1 with (0,0) at the top-left of that display.
public enum DesktopInputEvent: Sendable, Equatable {
    case click(point: SIMD2<Float>)
    case move(point: SIMD2<Float>)
}

/// Something that draws one wallpaper on one display.
/// One instance per display; the engine owns the view, frame pacing and power decisions.
@MainActor
public protocol WallpaperRuntime: AnyObject {
    /// Called once with the view to draw into. Set yourself as its delegate or add sublayers.
    func attach(to view: MTKView) throws
    func handle(_ event: DesktopInputEvent)
    /// Current settings values (keys from the manifest's settings schema).
    func apply(settings: [String: Double])
    func detach()
    /// Render one frame offscreen (previews, lock-screen still, tests).
    /// `clicks` are (point, secondsAgo) pairs to show interaction in the snapshot.
    func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage
    /// The governor's decision for this display (0 = paused). Metal runtimes can ignore it because
    /// the engine pauses their view; video/web runtimes must stop their own playback.
    func setFrameBudget(_ fps: Int)
    func renderFrame(size: CGSize, time: Double, dt: Double) throws -> CGImage
    /// System audio: loudness 0…1 and whether a beat was just detected (packs with "audio" only).
    func setAudio(level: Float, beat: Bool)
}

public extension WallpaperRuntime {
    func setFrameBudget(_ fps: Int) {}
    func setAudio(level: Float, beat: Bool) {}
    /// Advance by `dt` and render the frame at `time` (video export). Stateless runtimes just render a still.
    func renderFrame(size: CGSize, time: Double, dt: Double) throws -> CGImage {
        try renderStill(size: size, time: time, clicks: [])
    }
}

/// Builds runtimes for a pack. Native scenes (e.g. the koi pond) register themselves here,
/// so the engine never has to know about a specific wallpaper.
@MainActor
public final class RuntimeFactory {
    public typealias SceneBuilder = @MainActor (WallpaperPack, MTLDevice) throws -> WallpaperRuntime

    public static let shared = RuntimeFactory()
    private var scenes: [String: SceneBuilder] = [:]
    /// Fixed seed for scenes (exports need two identical instances to crossfade a seamless loop).
    /// nil = a fresh random scene each time.
    public var sceneSeed: UInt64?

    public func registerScene(_ id: String, builder: @escaping SceneBuilder) { scenes[id] = builder }

    public func makeRuntime(for pack: WallpaperPack, device: MTLDevice) throws -> WallpaperRuntime {
        switch pack.manifest.type {
        case .shader:
            return try ShaderRuntime(pack: pack, device: device)
        case .scene:
            guard let build = scenes[pack.manifest.entry] else { throw PackError.missingEntry("scene '\(pack.manifest.entry)'") }
            return try build(pack, device)
        case .video:
            return try VideoRuntime(pack: pack)
        case .web:
            return try WebRuntime(pack: pack)
        }
    }
}

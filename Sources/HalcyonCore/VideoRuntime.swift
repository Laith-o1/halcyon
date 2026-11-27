import AppKit
import AVFoundation
import MetalKit

/// Plays a looping, muted video pack (`entry` = .mov/.mp4, ideally HEVC so the media engine
/// decodes it in hardware). Playback stops completely whenever the governor says 0 fps.
@MainActor
public final class VideoRuntime: WallpaperRuntime {
    private let url: URL
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var layer: AVPlayerLayer?
    private var playing = false

    public init(pack: WallpaperPack) throws {
        guard let folder = pack.folder else { throw PackError.missingEntry(pack.manifest.entry) }
        url = folder.appendingPathComponent(pack.manifest.entry)
        guard FileManager.default.fileExists(atPath: url.path) else { throw PackError.missingEntry(pack.manifest.entry) }
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false   // a wallpaper must never keep the screen awake
        player.actionAtItemEnd = .advance
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        looper = AVPlayerLooper(player: player, templateItem: item)
    }

    public func attach(to view: MTKView) throws {
        view.wantsLayer = true
        let l = AVPlayerLayer(player: player)
        l.videoGravity = .resizeAspectFill
        l.frame = view.bounds
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(l)
        layer = l
    }

    public func detach() {
        player.pause()
        looper?.disableLooping()
        layer?.removeFromSuperlayer()
        layer = nil
    }

    public func handle(_ event: DesktopInputEvent) {}
    public func apply(settings: [String: Double]) {}

    public func setFrameBudget(_ fps: Int) {
        if fps > 0, !playing { player.play(); playing = true }
        if fps == 0, playing { player.pause(); playing = false }
    }

    public var isPlaying: Bool { playing }

    public func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = size
        let duration = CMTimeGetSeconds(asset.duration)
        let t = duration > 0 ? time.truncatingRemainder(dividingBy: duration) : 0
        return try gen.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil)
    }
}

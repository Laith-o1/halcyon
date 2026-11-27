import AVFoundation

/// Synchronous wrapper over AVFoundation's async `load(...)` APIs, for the few places that need
/// an answer immediately (local files only, so this returns quickly).
enum AssetInfo {
    struct Info { var playable: Bool; var hasVideo: Bool; var duration: Double }

    private final class Box: @unchecked Sendable { var info = Info(playable: false, hasVideo: false, duration: 0) }

    static func load(_ url: URL) -> Info {
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            let asset = AVURLAsset(url: url)
            if let (playable, duration) = try? await asset.load(.isPlayable, .duration) {
                let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                box.info = Info(playable: playable, hasVideo: !tracks.isEmpty, duration: CMTimeGetSeconds(duration))
            }
            done.signal()
        }
        done.wait()
        return box.info
    }
}

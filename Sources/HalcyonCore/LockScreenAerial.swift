import AVFoundation
import Foundation

/// Puts a Halcyon loop on the lock screen by swapping the video of an already-downloaded
/// Apple Aerial in the *user's* Aerial store (no admin rights, nothing outside ~/Library).
/// See docs/re-notes/01-lock-screen-aerials.md for how this was worked out.
///
/// Safety rules:
/// - The original Apple video is moved (not deleted) to Halcyon's backup folder before anything is written.
/// - `restore` moves it back byte-for-byte. Re-installing never overwrites an existing backup.
public struct LockScreenAerial {
    public struct Aerial: Equatable {
        public var id: String
        public var name: String
        public var hasVideo: Bool
        public var isHalcyon: Bool
    }

    public let store: URL
    public let backups: URL

    public init(store: URL = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials"),
                backups: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Halcyon/Backups/aerials")) {
        self.store = store
        self.backups = backups
    }

    var videos: URL { store.appendingPathComponent("videos") }
    func video(_ id: String) -> URL { videos.appendingPathComponent("\(id).mov") }
    func backup(_ id: String) -> URL { backups.appendingPathComponent("\(id).mov") }

    /// Aerials from the catalog whose video is downloaded on this Mac.
    public func downloaded() throws -> [Aerial] {
        let data = try Data(contentsOf: store.appendingPathComponent("manifest/entries.json"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let assets = json?["assets"] as? [[String: Any]] ?? []
        return assets.compactMap { a in
            guard let id = a["id"] as? String else { return nil }
            let has = FileManager.default.fileExists(atPath: video(id).path)
            guard has else { return nil }
            return Aerial(id: id, name: a["accessibilityLabel"] as? String ?? id, hasVideo: true,
                          isHalcyon: FileManager.default.fileExists(atPath: backup(id).path))
        }
    }

    /// Swap `loop` in as the video of Aerial `id`. The original is kept in the backup folder.
    public func install(loop: URL, asAerial id: String) throws {
        let fm = FileManager.default
        let target = video(id)
        guard fm.fileExists(atPath: target.path) else {
            throw PackError.invalid("Aerial \(id) is not downloaded; pick it once in System Settings > Wallpaper first")
        }
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: backup(id).path) {
            try fm.moveItem(at: target, to: backup(id))           // keep Apple's original
        } else {
            try fm.removeItem(at: target)                         // a previous Halcyon loop
        }
        try fm.copyItem(at: loop, to: target)
        // Keep a private copy of the loop so the guard can re-apply it even if the source moves.
        let kept = backups.deletingLastPathComponent().appendingPathComponent("installed-loop.mov")
        if loop.standardizedFileURL != kept.standardizedFileURL {
            if fm.fileExists(atPath: kept.path) { try fm.removeItem(at: kept) }
            try fm.copyItem(at: loop, to: kept)
        }
        try saveRecord(loop: kept, id: id)
    }

    /// Put Apple's original video back.
    public func restore(aerial id: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backup(id).path) else { throw PackError.invalid("no Halcyon backup for \(id)") }
        if fm.fileExists(atPath: video(id).path) { try fm.removeItem(at: video(id)) }
        try fm.moveItem(at: backup(id), to: video(id))
        if loadRecord()?.aerialID == id { try? fm.removeItem(at: recordURL) }
    }

    // MARK: - Guard against macOS replacing our loop

    struct InstallRecord: Codable { var aerialID: String; var loopPath: String; var loopSize: Int64 }

    var recordURL: URL { backups.deletingLastPathComponent().appendingPathComponent("lockscreen.json") }

    func saveRecord(loop: URL, id: String) throws {
        let size = try FileManager.default.attributesOfItem(atPath: loop.path)[.size] as? Int64 ?? -1
        let data = try JSONEncoder().encode(InstallRecord(aerialID: id, loopPath: loop.path, loopSize: size))
        try FileManager.default.createDirectory(at: recordURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: recordURL, options: .atomic)
    }

    func loadRecord() -> InstallRecord? {
        (try? Data(contentsOf: recordURL)).flatMap { try? JSONDecoder().decode(InstallRecord.self, from: $0) }
    }

    /// If macOS replaced our loop (e.g. re-downloaded the Aerial), keep its new file as the backup
    /// and put the loop back. Returns true when something was re-applied.
    @discardableResult
    public func reapplyIfReplaced() throws -> Bool {
        guard let rec = loadRecord() else { return false }
        let fm = FileManager.default
        let target = video(rec.aerialID)
        guard fm.fileExists(atPath: rec.loopPath) else { return false }
        let current = (try? fm.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
        if current == rec.loopSize { return false }                 // still ours
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        if current != nil {
            if Self.isCompleteVideo(target) || !fm.fileExists(atPath: backup(rec.aerialID).path) {
                // A complete fresh Apple file becomes the backup (newest original wins).
                if fm.fileExists(atPath: backup(rec.aerialID).path) { try fm.removeItem(at: backup(rec.aerialID)) }
                try fm.moveItem(at: target, to: backup(rec.aerialID))
            } else {
                // Partial/unreadable download: never let it overwrite a good backup.
                try fm.removeItem(at: target)
            }
        }
        try fm.copyItem(at: URL(fileURLWithPath: rec.loopPath), to: target)
        return true
    }

    /// A playable movie with a video track and a real duration (not a half-written download).
    static func isCompleteVideo(_ url: URL) -> Bool {
        let asset = AVURLAsset(url: url)
        return asset.isPlayable && !asset.tracks(withMediaType: .video).isEmpty && CMTimeGetSeconds(asset.duration) > 0.5
    }

    public func restoreAll() throws -> [String] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        var restored: [String] = []
        for url in items where url.pathExtension == "mov" {
            let id = url.deletingPathExtension().lastPathComponent
            try restore(aerial: id)
            restored.append(id)
        }
        return restored
    }
}

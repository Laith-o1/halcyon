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
    }

    /// Put Apple's original video back.
    public func restore(aerial id: String) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backup(id).path) else { throw PackError.invalid("no Halcyon backup for \(id)") }
        if fm.fileExists(atPath: video(id).path) { try fm.removeItem(at: video(id)) }
        try fm.moveItem(at: backup(id), to: video(id))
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

import Foundation

/// Knows every installed wallpaper: built-ins registered by the app plus `*.halcyon`
/// folders in the user's Wallpapers directory.
@MainActor
public final class WallpaperRegistry {
    public private(set) var packs: [WallpaperPack] = []
    public private(set) var loadErrors: [String: String] = [:]
    private var builtIns: [WallpaperPack] = []
    private let userFolder: URL

    nonisolated public static var defaultUserFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Halcyon/Wallpapers", isDirectory: true)
    }

    public init(userFolder: URL = WallpaperRegistry.defaultUserFolder) {
        self.userFolder = userFolder
    }

    public func registerBuiltIn(_ pack: WallpaperPack) {
        builtIns.removeAll { $0.id == pack.id }
        builtIns.append(pack)
    }

    /// Additional folders scanned for packs (e.g. the repo's `Wallpapers/` during development).
    public var extraFolders: [URL] = []

    public func reload() {
        var found: [String: WallpaperPack] = [:]
        loadErrors = [:]
        for pack in builtIns { found[pack.id] = pack }
        try? FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
        for folder in extraFolders + [userFolder] {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in items where url.pathExtension == "halcyon" {
                do {
                    let pack = try WallpaperPack.load(from: url)
                    found[pack.id] = pack   // later folders (user) override earlier ones
                } catch {
                    loadErrors[url.lastPathComponent] = "\(error)"
                }
            }
        }
        packs = found.values.sorted { $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending }
    }

    public func pack(id: String) -> WallpaperPack? { packs.first { $0.id == id } }

    /// Validate a dropped `*.halcyon` folder and copy it into the user's Wallpapers folder
    /// (named after its manifest id, replacing an older copy). Returns the installed pack.
    @discardableResult
    public func importPack(from source: URL) throws -> WallpaperPack {
        guard source.pathExtension == "halcyon" else { throw PackError.invalid("not a .halcyon folder") }
        let checked = try WallpaperPack.load(from: source)          // refuse broken packs before copying
        guard checked.manifest.type != .scene else {
            throw PackError.invalid("scene packs are compiled into the app and can't be imported")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: userFolder, withIntermediateDirectories: true)
        let dest = userFolder.appendingPathComponent("\(checked.id).halcyon", isDirectory: true)
        if dest.standardizedFileURL != source.standardizedFileURL {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: source, to: dest)
        }
        reload()
        guard let pack = pack(id: checked.id) else { throw PackError.invalid("import failed") }
        return pack
    }

    /// True when the pack lives in the user's folder (can be removed from the gallery).
    public func isUserPack(_ pack: WallpaperPack) -> Bool {
        guard let f = pack.folder else { return false }
        return f.standardizedFileURL.path.hasPrefix(userFolder.standardizedFileURL.path)
    }

    public func removeUserPack(_ pack: WallpaperPack) throws {
        guard isUserPack(pack), let f = pack.folder else { throw PackError.invalid("only imported packs can be removed") }
        try FileManager.default.trashItem(at: f, resultingItemURL: nil)
        reload()
    }
}

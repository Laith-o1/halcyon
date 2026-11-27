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
}

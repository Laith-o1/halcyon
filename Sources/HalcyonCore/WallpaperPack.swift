import Foundation

/// The kind of renderer a wallpaper pack needs.
public enum WallpaperType: String, Codable, Sendable {
    /// A Metal fragment shader (`entry` is a `.metal` source file). Data-only, user-installable.
    case shader
    /// A native scene compiled into the app (`entry` is a scene identifier, e.g. `koi-pond`).
    case scene
    /// A looping video file (`entry` is a `.mov`/`.mp4`). Planned.
    case video
    /// A web page (`entry` is an `.html` file). Planned.
    case web
}

/// One user-tweakable setting declared by a pack. The settings UI is generated from these.
public struct SettingSpec: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case slider, toggle, color }
    public var key: String
    public var label: String
    public var kind: Kind
    public var defaultValue: Double
    public var min: Double?
    public var max: Double?

    public init(key: String, label: String, kind: Kind, defaultValue: Double, min: Double? = nil, max: Double? = nil) {
        self.key = key; self.label = label; self.kind = kind
        self.defaultValue = defaultValue; self.min = min; self.max = max
    }

    enum CodingKeys: String, CodingKey { case key, label, kind, min, max, defaultValue = "default" }
}

/// `manifest.json` at the root of a `*.halcyon` pack folder.
public struct WallpaperManifest: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var version: String
    public var author: String?
    public var type: WallpaperType
    public var entry: String
    /// Input the wallpaper reacts to: "click", "hover".
    public var interactive: [String]
    /// Frame rate on an idle desktop while plugged in.
    public var defaultFps: Int
    /// Drawable pixels per point (1 = non-Retina density). Soft scenes look identical at 1 and cost
    /// ~4x less GPU than 2; sharp line art can ask for 2.
    public var renderScale: Double
    public var settings: [SettingSpec]

    public init(id: String, name: String, version: String = "1.0.0", author: String? = nil,
                type: WallpaperType, entry: String, interactive: [String] = [],
                defaultFps: Int = 30, renderScale: Double = 1, settings: [SettingSpec] = []) {
        self.id = id; self.name = name; self.version = version; self.author = author
        self.type = type; self.entry = entry; self.interactive = interactive
        self.defaultFps = defaultFps; self.renderScale = renderScale; self.settings = settings
    }

    enum CodingKeys: String, CodingKey { case id, name, version, author, type, entry, interactive, defaultFps, renderScale, settings }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        author = try c.decodeIfPresent(String.self, forKey: .author)
        type = try c.decode(WallpaperType.self, forKey: .type)
        entry = try c.decode(String.self, forKey: .entry)
        interactive = try c.decodeIfPresent([String].self, forKey: .interactive) ?? []
        defaultFps = min(max(try c.decodeIfPresent(Int.self, forKey: .defaultFps) ?? 30, 1), 120)
        renderScale = min(max(try c.decodeIfPresent(Double.self, forKey: .renderScale) ?? 1, 0.5), 2)
        settings = try c.decodeIfPresent([SettingSpec].self, forKey: .settings) ?? []
    }

    /// Basic sanity checks so a broken pack can't crash or escape its folder.
    public func validate() throws {
        guard !id.isEmpty, id.range(of: #"^[a-z0-9][a-z0-9.\-]*$"#, options: .regularExpression) != nil else {
            throw PackError.invalid("id must be lowercase letters, digits, '.' or '-'")
        }
        guard !entry.isEmpty, !entry.hasPrefix("/"), !entry.contains("..") else {
            throw PackError.invalid("entry must be a relative path inside the pack")
        }
    }
}

public enum PackError: Error, Equatable, CustomStringConvertible {
    case invalid(String)
    case missingEntry(String)
    public var description: String {
        switch self {
        case .invalid(let m): return "invalid manifest: \(m)"
        case .missingEntry(let p): return "entry file not found: \(p)"
        }
    }
}

/// A loaded wallpaper: its manifest plus where its files live (nil for built-ins compiled into the app).
public struct WallpaperPack: Sendable, Equatable, Identifiable {
    public var manifest: WallpaperManifest
    public var folder: URL?
    /// Inline source for built-in packs that have no folder on disk.
    public var inlineSource: String?

    public var id: String { manifest.id }

    public init(manifest: WallpaperManifest, folder: URL? = nil, inlineSource: String? = nil) {
        self.manifest = manifest; self.folder = folder; self.inlineSource = inlineSource
    }

    public static func load(from folder: URL) throws -> WallpaperPack {
        let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        let manifest = try JSONDecoder().decode(WallpaperManifest.self, from: data)
        try manifest.validate()
        if manifest.type != .scene {
            let entry = folder.appendingPathComponent(manifest.entry)
            guard FileManager.default.fileExists(atPath: entry.path) else { throw PackError.missingEntry(manifest.entry) }
        }
        return WallpaperPack(manifest: manifest, folder: folder)
    }

    /// Text of the entry file (shader source), from disk or inline.
    public func entrySource() throws -> String {
        if let inlineSource { return inlineSource }
        guard let folder else { throw PackError.missingEntry(manifest.entry) }
        return try String(contentsOf: folder.appendingPathComponent(manifest.entry), encoding: .utf8)
    }
}

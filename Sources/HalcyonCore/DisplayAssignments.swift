import AppKit

/// Which wallpaper each display shows. Keys are display UUIDs (stable across reboots and
/// reconnects, unlike CGDirectDisplayID). Displays without an entry follow the main choice.
public struct DisplayAssignments: Codable, Equatable, Sendable {
    public var overrides: [String: String] = [:]   // display UUID -> pack id

    public init() {}

    public func packID(forDisplay uuid: String?, default main: String?) -> String? {
        if let uuid, let id = overrides[uuid] { return id }
        return main
    }

    public mutating func set(_ packID: String?, forDisplay uuid: String) {
        overrides[uuid] = packID
    }

    /// Drop entries pointing at packs that no longer exist.
    public mutating func prune(validIDs: Set<String>) {
        overrides = overrides.filter { validIDs.contains($0.value) }
    }
}

public extension NSScreen {
    /// Stable identifier for this display.
    var displayUUID: String? {
        guard let cf = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, cf) as String?
    }
}

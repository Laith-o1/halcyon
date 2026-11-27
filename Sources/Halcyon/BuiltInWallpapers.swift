import Foundation
import HalcyonCore

/// Wallpapers compiled into the app. Native scenes register their runtime builder with
/// `RuntimeFactory` and add a manifest here; the engine itself stays wallpaper-agnostic.
@MainActor
enum BuiltInWallpapers {
    static func register(in registry: WallpaperRegistry) {
        // Scenes are added here as they are built (Phase 2: koi pond).
    }
}

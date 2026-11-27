import Foundation
import HalcyonCore
import HalcyonScenes

/// Wallpapers compiled into the app. Native scenes register their runtime builder with
/// `RuntimeFactory` and add a manifest here; the engine itself stays wallpaper-agnostic.
@MainActor
enum BuiltInWallpapers {
    static func register(in registry: WallpaperRegistry) {
        KoiPondRuntime.register(in: registry)
        GalaxyRuntime.register(in: registry)
        AquariumRuntime.register(in: registry)
    }
}

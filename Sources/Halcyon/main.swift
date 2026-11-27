import AppKit
import HalcyonCore

// Halcyon: menu-bar live wallpaper engine.
// Dev flags:  --packs <dir>     also load *.halcyon packs from <dir>
//             --wallpaper <id>  start with this wallpaper

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu bar only, no Dock icon
    withExtendedLifetime(delegate) { app.run() }
}

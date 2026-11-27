import AppKit
import HalcyonCore
import HalcyonScenes
import MetalKit
import ScreenSaver

/// Halcyon as a macOS screen saver. Shows any shader or scene wallpaper (web packs are skipped:
/// the screen-saver host is a poor place for a WebView). No one clicks a screen saver, so it
/// drops a gentle ripple every few seconds to keep interactive scenes alive.
@objc(HalcyonSaverView)
public final class HalcyonSaverView: ScreenSaverView {
    static let moduleName = "app.halcyon.saver"
    private var metalView: MTKView?
    private var runtime: WallpaperRuntime?
    private var nextRipple = Date().addingTimeInterval(3)
    private let registry = WallpaperRegistry()
    private var picker: NSPopUpButton?
    private var sheet: NSWindow?

    /// Exposed for tests / diagnostics.
    @objc public private(set) var activePackID: String?

    static var defaults: ScreenSaverDefaults? { ScreenSaverDefaults(forModuleWithName: moduleName) }

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30.0
        loadRegistry()
        start()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        animationTimeInterval = 1.0 / 30.0
        loadRegistry()
        start()
    }

    private func loadRegistry() {
        if let res = Bundle(for: Self.self).resourceURL?.appendingPathComponent("Wallpapers"),
           FileManager.default.fileExists(atPath: res.path) {
            registry.extraFolders = [res]
        }
        KoiPondRuntime.register(in: registry)
        GalaxyRuntime.register(in: registry)
        AquariumRuntime.register(in: registry)
        registry.reload()
    }

    var choices: [WallpaperPack] { registry.packs.filter { $0.manifest.type == .shader || $0.manifest.type == .scene } }

    private func start() {
        runtime?.detach(); metalView?.removeFromSuperview()
        runtime = nil; metalView = nil
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let wanted = Self.defaults?.string(forKey: "wallpaper") ?? KoiPondRuntime.sceneID
        guard let pack = choices.first(where: { $0.id == wanted }) ?? choices.first else { return }
        let view = MTKView(frame: bounds, device: device)
        view.autoresizingMask = [.width, .height]
        view.enableSetNeedsDisplay = false
        view.isPaused = true                         // driven by animateOneFrame
        view.framebufferOnly = true
        let scale = min(pack.manifest.renderScale, Double(window?.backingScaleFactor ?? 2))
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: max(bounds.width, 1) * scale, height: max(bounds.height, 1) * scale)
        do {
            let rt = try RuntimeFactory.shared.makeRuntime(for: pack, device: device)
            try rt.attach(to: view)
            addSubview(view)
            metalView = view
            runtime = rt
            activePackID = pack.id
        } catch {
            NSLog("Halcyon saver: %@", "\(error)")
        }
    }

    public override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        guard let v = metalView, let pack = activePackID.flatMap(registry.pack(id:)) else { return }
        let scale = min(pack.manifest.renderScale, Double(window?.backingScaleFactor ?? 2))
        v.drawableSize = CGSize(width: max(bounds.width, 1) * scale, height: max(bounds.height, 1) * scale)
    }

    public override func animateOneFrame() {
        if Date() >= nextRipple, let rt = runtime {
            rt.handle(.click(point: SIMD2(Float.random(in: 0.2...0.8), Float.random(in: 0.25...0.75))))
            nextRipple = Date().addingTimeInterval(Double.random(in: 5...9))
        }
        metalView?.draw()
    }

    public override func draw(_ rect: NSRect) {
        NSColor.black.setFill(); rect.fill()
    }

    // MARK: Options sheet

    public override var hasConfigureSheet: Bool { true }

    public override var configureSheet: NSWindow? {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        let label = NSTextField(labelWithString: "Wallpaper:")
        label.frame = NSRect(x: 20, y: 80, width: 80, height: 20)
        let popup = NSPopUpButton(frame: NSRect(x: 100, y: 75, width: 220, height: 28))
        for p in choices { popup.addItem(withTitle: p.manifest.name); popup.lastItem?.representedObject = p.id }
        if let i = choices.firstIndex(where: { $0.id == activePackID }) { popup.selectItem(at: i) }
        let ok = NSButton(title: "OK", target: self, action: #selector(closeSheet))
        ok.frame = NSRect(x: 240, y: 15, width: 80, height: 32)
        ok.keyEquivalent = "\r"
        [label, popup, ok].forEach { w.contentView?.addSubview($0) }
        picker = popup; sheet = w
        return w
    }

    @objc private func closeSheet() {
        if let id = picker?.selectedItem?.representedObject as? String {
            Self.defaults?.set(id, forKey: "wallpaper")
            Self.defaults?.synchronize()
            start()
        }
        if let sheet { sheet.sheetParent?.endSheet(sheet) ?? sheet.close() }
    }
}

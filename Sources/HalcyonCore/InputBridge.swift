import AppKit

/// Turns global mouse activity into wallpaper input, but only when the pointer is over
/// empty desktop (no app window, menu bar or Dock above it). No Accessibility permission needed:
/// global monitors for mouse events are allowed; we never read keystrokes.
@MainActor
public final class InputBridge {
    public typealias Handler = @MainActor (_ screen: NSScreen, _ event: DesktopInputEvent) -> Void

    private var monitors: [Any] = []
    private let handler: Handler
    private var lastMove = 0.0
    public var trackHover = false

    public init(handler: @escaping Handler) { self.handler = handler }

    public func start() {
        stop()
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dispatch(click: true) }
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dispatch(click: false) }
        }) { monitors.append(m) }
    }

    public func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    private func dispatch(click: Bool) {
        if !click {
            guard trackHover else { return }
            let t = ProcessInfo.processInfo.systemUptime
            guard t - lastMove > 1.0 / 30.0 else { return }   // hover capped at 30 Hz
            lastMove = t
        }
        let p = NSEvent.mouseLocation   // global, bottom-left origin
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) else { return }
        guard Self.isEmptyDesktop(at: p) else { return }
        let f = screen.frame
        let uv = SIMD2<Float>(Float((p.x - f.minX) / f.width), Float(1 - (p.y - f.minY) / f.height))
        handler(screen, click ? .click(point: uv) : .move(point: uv))
    }

    /// True when no normal window, menu bar or Dock is under the point.
    /// Uses window bounds + layer only (available without Screen Recording permission).
    static func isEmptyDesktop(at cocoaPoint: NSPoint) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        // CGWindow coordinates: top-left origin of the primary display.
        let q = CGPoint(x: cocoaPoint.x, y: primary.frame.maxY - cocoaPoint.y)
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return true }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer >= 0,
                  (w[kCGWindowOwnerPID as String] as? Int32) != me,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { continue }
            if (w[kCGWindowAlpha as String] as? Double ?? 1) < 0.01 { continue }
            if rect.contains(q) { return false }
        }
        return true
    }
}

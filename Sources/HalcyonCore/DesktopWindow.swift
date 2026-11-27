import AppKit
import MetalKit

/// A borderless window that sits at desktop level on one display, under the icons,
/// on every Space, and never takes mouse events (clicks fall through to Finder).
@MainActor
public final class DesktopWindow: NSWindow {
    public let metalView: MTKView
    public let screenID: CGDirectDisplayID
    private var hasDrawn = false

    public init(screen: NSScreen, device: MTLDevice, renderScale: Double = 1) {
        screenID = screen.displayID
        metalView = MTKView(frame: NSRect(origin: .zero, size: screen.frame.size), device: device)
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        ignoresMouseEvents = true
        isOpaque = true
        hasShadow = false
        backgroundColor = .black
        isReleasedWhenClosed = false
        animationBehavior = .none

        metalView.autoresizingMask = [.width, .height]
        metalView.enableSetNeedsDisplay = false
        metalView.isPaused = true
        metalView.framebufferOnly = true
        // Render at the pack's density (default 1 px/pt): fewer pixels = less energy; the
        // compositor scales the drawable up to the display.
        let scale = min(renderScale, Double(screen.backingScaleFactor))
        metalView.autoResizeDrawable = false
        metalView.drawableSize = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        metalView.layer?.magnificationFilter = .linear
        contentView = metalView
        setFrame(screen.frame, display: false)
    }

    /// 0 pauses the view entirely (last frame stays on screen).
    public func setFps(_ fps: Int) {
        if fps <= 0 {
            metalView.isPaused = true
            if !hasDrawn { metalView.draw() }   // always show at least one frame
            hasDrawn = true
        } else {
            metalView.preferredFramesPerSecond = fps
            metalView.isPaused = false
            hasDrawn = true
        }
    }

    public var isVisibleOnScreen: Bool { occlusionState.contains(.visible) }
}

public extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

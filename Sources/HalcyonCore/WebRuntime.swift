import AppKit
import MetalKit
import WebKit

/// Runs a web pack (`entry` = index.html) in a WKWebView behind the desktop.
///
/// JS bridge (`window.halcyon`):
///   halcyon.fps / halcyon.paused / halcyon.settings
///   window events: "halcyon:click" {x,y}, "halcyon:move" {x,y}, "halcyon:settings" {…}
/// `requestAnimationFrame` is throttled to the governor's fps and fully parked at 0 fps.
/// Sandboxing: non-persistent storage, file access limited to the pack folder, network blocked.
@MainActor
public final class WebRuntime: NSObject, WallpaperRuntime, WKNavigationDelegate {
    private let pack: WallpaperPack
    private let entry: URL
    private let folder: URL
    private let webView: WKWebView
    private var loaded = false
    private var pendingJS: [String] = []
    private var settings: [String: Double] = [:]

    static let bridge = """
    (function () {
      const h = window.halcyon = { fps: 30, paused: false, settings: {}, _parked: [] };
      const raf = window.requestAnimationFrame.bind(window);
      let last = 0;
      window.requestAnimationFrame = function (cb) {
        return raf(function tick(t) {
          if (h.paused) { h._parked.push(cb); return; }
          if (t - last < 1000 / h.fps - 1) { raf(tick); return; }
          last = t; cb(t);
        });
      };
      h._set = function (fps) {
        h.fps = Math.max(1, fps); const was = h.paused; h.paused = fps <= 0;
        if (was && !h.paused) { const p = h._parked; h._parked = []; p.forEach(cb => window.requestAnimationFrame(cb)); }
      };
      h._emit = function (name, detail) { window.dispatchEvent(new CustomEvent(name, { detail })); };
    })();
    """

    /// WebKit content rules don't support `|` disjunctions, so one rule per scheme.
    public static let blockNetworkRules = """
    [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
     {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}]
    """

    public init(pack: WallpaperPack) throws {
        guard let folder = pack.folder else { throw PackError.missingEntry(pack.manifest.entry) }
        self.pack = pack
        self.folder = folder
        entry = folder.appendingPathComponent(pack.manifest.entry)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.suppressesIncrementalRendering = true
        config.userContentController.addUserScript(
            WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        super.init()
        webView.navigationDelegate = self
        for s in pack.manifest.settings { settings[s.key] = s.defaultValue }

        // Block all network loads, then load the page. Compiling the rule list is async but fast.
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "halcyon-block-network", encodedContentRuleList: Self.blockNetworkRules
        ) { [weak self] list, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let list { self.webView.configuration.userContentController.add(list) }
                else { NSLog("Halcyon: network block rules failed to compile; refusing to load web pack"); return }
                self.webView.loadFileURL(self.entry, allowingReadAccessTo: self.folder)
            }
        }
    }

    public func attach(to view: MTKView) throws {
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
    }

    public func detach() {
        webView.stopLoading()
        webView.removeFromSuperview()
    }

    public func handle(_ event: DesktopInputEvent) {
        switch event {
        case .click(let p): run("halcyon._emit('halcyon:click',{x:\(p.x),y:\(p.y)})")
        case .move(let p):  run("halcyon._emit('halcyon:move',{x:\(p.x),y:\(p.y)})")
        }
    }

    public func apply(settings new: [String: Double]) {
        for (k, v) in new { settings[k] = v }
        guard let json = try? JSONSerialization.data(withJSONObject: settings),
              let s = String(data: json, encoding: .utf8) else { return }
        run("halcyon.settings=\(s);halcyon._emit('halcyon:settings',halcyon.settings)")
    }

    public func setAudio(level: Float, beat: Bool) {
        guard loaded else { return }
        webView.evaluateJavaScript("halcyon._emit('halcyon:audio',{level:\(level),beat:\(beat)})")
    }

    public func setFrameBudget(_ fps: Int) {
        run("halcyon._set(\(fps))")
        webView.setAllMediaPlaybackSuspended(fps == 0)
    }

    public var isLoaded: Bool { loaded }

    /// Evaluate JS and wait for the result (tests).
    public func evaluate(_ js: String, timeout: TimeInterval = 5) throws -> Any? {
        var result: Any?, done = false, failure: Error?
        webView.evaluateJavaScript(js) { r, e in result = r; failure = e; done = true }
        try spin(until: { done }, timeout: timeout)
        if let failure { throw failure }
        return result
    }

    /// Run an async JS function body (may `await`) and wait for its result (tests).
    public func evaluateAsync(_ body: String, timeout: TimeInterval = 8) throws -> Any? {
        var result: Any?, done = false, failure: Error?
        webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { r in
            switch r { case .success(let v): result = v; case .failure(let e): failure = e }
            done = true
        }
        try spin(until: { done }, timeout: timeout)
        if let failure { throw failure }
        return result
    }

    public func waitUntilLoaded(timeout: TimeInterval = 10) throws {
        try spin(until: { self.loaded }, timeout: timeout)
    }

    public func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage {
        try waitUntilLoaded()
        // Pages only animate inside a window; host the view off-screen briefly when detached.
        var host: NSWindow?
        if webView.window == nil {
            let w = NSWindow(contentRect: CGRect(x: -30000, y: -30000, width: size.width, height: size.height),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = webView
            w.orderFrontRegardless()
            host = w
        }
        defer {
            if let host { webView.removeFromSuperview(); host.orderOut(nil); host.close() }
        }
        if webView.frame.size != size { webView.frame = CGRect(origin: .zero, size: size) }
        let settle = Date().addingTimeInterval(max(1.5, min(time, 5)))
        try spin(until: { Date() > settle }, timeout: 10)
        var image: NSImage?, done = false
        webView.takeSnapshot(with: nil) { img, _ in image = img; done = true }
        try spin(until: { done }, timeout: 10)
        guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw PackError.invalid("web snapshot failed")
        }
        return cg
    }

    // MARK: WKNavigationDelegate

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the pack's own files may be shown.
        let ok = action.request.url.map { $0.isFileURL && $0.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path) } ?? false
        decisionHandler(ok ? .allow : .cancel)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        apply(settings: [:])
        pendingJS.forEach { webView.evaluateJavaScript($0) }
        pendingJS.removeAll()
    }

    // MARK: helpers

    private func run(_ js: String) {
        if loaded { webView.evaluateJavaScript(js) } else { pendingJS.append(js) }
    }

    private func spin(until cond: () -> Bool, timeout: TimeInterval) throws {
        let end = Date().addingTimeInterval(timeout)
        while !cond() {
            if Date() > end { throw PackError.invalid("web runtime timed out") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }
}

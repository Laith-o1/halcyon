import WebKit
import XCTest
@testable import HalcyonCore

@MainActor
final class WebRuntimeTests: XCTestCase {
    private var repoWallpapers: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Wallpapers")
    }

    func testFirefliesPackLoadsBridgeAndPauses() throws {
        let pack = try WallpaperPack.load(from: repoWallpapers.appendingPathComponent("fireflies.halcyon"))
        let web = try XCTUnwrap(try RuntimeFactory.shared.makeRuntime(for: pack, device: MTLCreateSystemDefaultDevice()!) as? WebRuntime)
        try web.waitUntilLoaded()
        XCTAssertEqual(try web.evaluate("typeof halcyon") as? String, "object")
        XCTAssertEqual(try web.evaluate("halcyon.settings.count") as? Int, 90, "manifest defaults reach the page")

        web.setFrameBudget(0)
        XCTAssertEqual(try web.evaluate("halcyon.paused") as? Bool, true)
        web.setFrameBudget(15)
        XCTAssertEqual(try web.evaluate("halcyon.paused") as? Bool, false)
        XCTAssertEqual(try web.evaluate("halcyon.fps") as? Int, 15)

        web.handle(.click(point: SIMD2(0.5, 0.5)))
        XCTAssertNotNil(try web.evaluate("1"))

        let img = try web.renderStill(size: CGSize(width: 320, height: 200), time: 0, clicks: [])
        XCTAssertGreaterThan(img.width, 0)
        web.detach()
    }

    func testBlockRulesCompile() throws {
        var compiled: WKContentRuleList?, error: Error?, done = false
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "test-\(UUID().uuidString)",
                                                               encodedContentRuleList: WebRuntime.blockNetworkRules) { l, e in
            compiled = l; error = e; done = true
        }
        let end = Date().addingTimeInterval(5)
        while !done && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(error); XCTAssertNotNil(compiled, "network block rules must compile")
    }

    func testNetworkIsBlocked() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("net-\(UUID().uuidString).halcyon")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"id":"net","name":"Net","type":"web","entry":"index.html"}"#.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        try Data("<html><body>hi</body></html>".utf8).write(to: dir.appendingPathComponent("index.html"))
        let web = try WebRuntime(pack: try WallpaperPack.load(from: dir))
        try web.waitUntilLoaded()
        // fetch() to the network must fail (content blocker), not hang or succeed.
        let r = try web.evaluateAsync("try { await fetch('https://example.com/'); return 'ok' } catch (e) { return 'blocked' }")
        XCTAssertEqual(r as? String, "blocked")
    }
}

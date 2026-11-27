import XCTest
@testable import HalcyonCore

final class PowerPolicyTests: XCTestCase {
    let policy = PowerPolicy()

    func testIdlePluggedInUsesManifestDefault() {
        XCTAssertEqual(policy.targetFps(for: PowerState(), manifestDefault: 30), 30)
    }

    func testHiddenLockedAsleepOrPausedIsZero() {
        for mutate in [{ (s: inout PowerState) in s.wallpaperVisible = false },
                       { $0.screenLocked = true }, { $0.displayAsleep = true }, { $0.userPaused = true }] {
            var s = PowerState(); mutate(&s)
            XCTAssertEqual(policy.targetFps(for: s, manifestDefault: 30), 0)
        }
    }

    func testBatteryModes() {
        var s = PowerState(); s.onBattery = true
        var p = policy
        p.batteryMode = .pause;   XCTAssertEqual(p.targetFps(for: s, manifestDefault: 30), 0)
        p.batteryMode = .reduced; XCTAssertEqual(p.targetFps(for: s, manifestDefault: 30), 15)
        p.batteryMode = .full;    XCTAssertEqual(p.targetFps(for: s, manifestDefault: 30), 30)
        s.onBattery = false; s.lowPowerMode = true
        p.batteryMode = .pause;   XCTAssertEqual(p.targetFps(for: s, manifestDefault: 30), 0)
    }

    func testInteractionBoostThenSettle() {
        var s = PowerState(); s.secondsSinceInteraction = 0.5
        XCTAssertEqual(policy.targetFps(for: s, manifestDefault: 30), 60)
        s.secondsSinceInteraction = 5
        XCTAssertEqual(policy.targetFps(for: s, manifestDefault: 30), 30)
    }

    func testReducedModeCapsBoost() {
        var s = PowerState(); s.onBattery = true; s.secondsSinceInteraction = 0.1
        var p = policy; p.batteryMode = .reduced
        XCTAssertEqual(p.targetFps(for: s, manifestDefault: 30), 15)
    }

    func testThermal() {
        var s = PowerState(); s.thermal = .serious
        XCTAssertEqual(policy.targetFps(for: s, manifestDefault: 30), 15)
        s.thermal = .critical
        XCTAssertEqual(policy.targetFps(for: s, manifestDefault: 30), 0)
    }
}

final class ManifestTests: XCTestCase {
    func testDecodeWithDefaults() throws {
        let json = #"{"id":"calm-water","name":"Calm Water","type":"shader","entry":"water.metal"}"#
        let m = try JSONDecoder().decode(WallpaperManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.defaultFps, 30)
        XCTAssertEqual(m.interactive, [])
        XCTAssertNoThrow(try m.validate())
    }

    func testSettingsDefaultKey() throws {
        let json = #"{"id":"x","name":"X","type":"shader","entry":"a.metal","settings":[{"key":"speed","label":"Speed","kind":"slider","default":0.6,"min":0,"max":2}]}"#
        let m = try JSONDecoder().decode(WallpaperManifest.self, from: Data(json.utf8))
        XCTAssertEqual(m.settings.first?.defaultValue, 0.6)
    }

    func testRejectsEscapingEntryAndBadId() {
        XCTAssertThrowsError(try WallpaperManifest(id: "x", name: "X", type: .shader, entry: "../../etc/passwd").validate())
        XCTAssertThrowsError(try WallpaperManifest(id: "x", name: "X", type: .shader, entry: "/abs.metal").validate())
        XCTAssertThrowsError(try WallpaperManifest(id: "Bad ID", name: "X", type: .shader, entry: "a.metal").validate())
    }

    func testFpsClamped() throws {
        let json = #"{"id":"x","name":"X","type":"shader","entry":"a.metal","defaultFps":1000}"#
        XCTAssertEqual(try JSONDecoder().decode(WallpaperManifest.self, from: Data(json.utf8)).defaultFps, 120)
    }
}

@MainActor
final class ShaderPackTests: XCTestCase {
    /// Every shader pack in the repo must compile against the engine header.
    func testRepoShaderPacksCompile() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Wallpapers")
        let packs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "halcyon" }
        XCTAssertFalse(packs.isEmpty)
        for url in packs {
            let pack = try WallpaperPack.load(from: url)
            guard pack.manifest.type == .shader else { continue }
            XCTAssertNoThrow(try ShaderRuntime(pack: pack, device: device), pack.id)
        }
    }
}

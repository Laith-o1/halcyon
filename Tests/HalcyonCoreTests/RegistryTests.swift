import XCTest
@testable import HalcyonCore

@MainActor
final class RegistryTests: XCTestCase {
    func testImportCopiesValidPackAndRejectsBadOnes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let user = root.appendingPathComponent("user")
        let reg = WallpaperRegistry(userFolder: user)
        reg.reload()
        XCTAssertTrue(reg.packs.isEmpty)

        // A valid shader pack in a download folder, with an arbitrary folder name.
        let src = root.appendingPathComponent("Downloaded Thing.halcyon")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try Data(#"{"id":"plasma","name":"Plasma","type":"shader","entry":"p.metal"}"#.utf8).write(to: src.appendingPathComponent("manifest.json"))
        try Data("float4 wallpaper(float2 uv, constant HalcyonUniforms& u) { return float4(uv, 0.5, 1); }".utf8)
            .write(to: src.appendingPathComponent("p.metal"))

        let pack = try reg.importPack(from: src)
        XCTAssertEqual(pack.id, "plasma")
        XCTAssertTrue(FileManager.default.fileExists(atPath: user.appendingPathComponent("plasma.halcyon/p.metal").path))
        XCTAssertTrue(reg.isUserPack(pack))
        XCTAssertNoThrow(try reg.importPack(from: src), "re-import replaces")

        // Broken: entry missing.
        let bad = root.appendingPathComponent("bad.halcyon")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data(#"{"id":"bad","name":"Bad","type":"shader","entry":"missing.metal"}"#.utf8).write(to: bad.appendingPathComponent("manifest.json"))
        XCTAssertThrowsError(try reg.importPack(from: bad))
        XCTAssertNil(reg.pack(id: "bad"))
        XCTAssertThrowsError(try reg.importPack(from: root.appendingPathComponent("user")), "not a .halcyon folder")
    }
}

final class DisplayAssignmentsTests: XCTestCase {
    func testOverridesFallbackAndPrune() throws {
        var a = DisplayAssignments()
        XCTAssertEqual(a.packID(forDisplay: "D1", default: "koi-pond"), "koi-pond")
        a.set("galaxy", forDisplay: "D2")
        XCTAssertEqual(a.packID(forDisplay: "D2", default: "koi-pond"), "galaxy")
        XCTAssertEqual(a.packID(forDisplay: nil, default: "koi-pond"), "koi-pond")
        a.set(nil, forDisplay: "D2")
        XCTAssertEqual(a.packID(forDisplay: "D2", default: "koi-pond"), "koi-pond")
        a.set("deleted-pack", forDisplay: "D3"); a.set("galaxy", forDisplay: "D4")
        a.prune(validIDs: ["galaxy", "koi-pond"])
        XCTAssertEqual(a.overrides, ["D4": "galaxy"])
        let round = try JSONDecoder().decode(DisplayAssignments.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(round, a)
    }
}

final class UpdateCheckerTests: XCTestCase {
    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isNewer("v0.2.0", than: "0.1.0"))
        XCTAssertTrue(UpdateChecker.isNewer("1.2.10", than: "1.2.9"))
        XCTAssertFalse(UpdateChecker.isNewer("v0.1.0", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.1", than: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isNewer("0.9.9", than: "1.0"))
    }

    func testParseSkipsDraftsAndPrereleases() {
        let ok = #"{"tag_name":"v0.2.0","html_url":"https://github.com/x/y/releases/tag/v0.2.0","body":"notes"}"#
        XCTAssertEqual(UpdateChecker.parse(Data(ok.utf8))?.version, "v0.2.0")
        let pre = #"{"tag_name":"v0.3.0-beta","html_url":"https://x","prerelease":true}"#
        XCTAssertNil(UpdateChecker.parse(Data(pre.utf8)))
        XCTAssertNil(UpdateChecker.parse(Data("not json".utf8)))
    }
}

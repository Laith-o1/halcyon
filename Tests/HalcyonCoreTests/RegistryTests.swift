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

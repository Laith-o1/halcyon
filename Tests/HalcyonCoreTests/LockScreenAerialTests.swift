import XCTest
@testable import HalcyonCore

final class LockScreenAerialTests: XCTestCase {
    func testInstallBacksUpAndRestoreIsByteExact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("aerial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("aerials"), backups = root.appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: store.appendingPathComponent("videos"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: store.appendingPathComponent("manifest"), withIntermediateDirectories: true)
        let id = "4C108785-A7BA-422E-9C79-B0129F1D5550"
        try Data(#"{"assets":[{"id":"\#(id)","accessibilityLabel":"Tahoe Day"},{"id":"X","accessibilityLabel":"Not downloaded"}]}"#.utf8)
            .write(to: store.appendingPathComponent("manifest/entries.json"))
        let original = Data("APPLE-ORIGINAL".utf8)
        try original.write(to: store.appendingPathComponent("videos/\(id).mov"))
        let loop1 = root.appendingPathComponent("loop1.mov"), loop2 = root.appendingPathComponent("loop2.mov")
        try Data("HALCYON-1".utf8).write(to: loop1); try Data("HALCYON-2".utf8).write(to: loop2)

        let ls = LockScreenAerial(store: store, backups: backups)
        XCTAssertEqual(try ls.downloaded().map(\.name), ["Tahoe Day"])

        try ls.install(loop: loop1, asAerial: id)
        try ls.install(loop: loop2, asAerial: id)          // reinstall must not clobber the backup
        XCTAssertEqual(try Data(contentsOf: ls.video(id)), Data("HALCYON-2".utf8))
        XCTAssertEqual(try Data(contentsOf: ls.backup(id)), original)
        XCTAssertTrue(try ls.downloaded()[0].isHalcyon)

        // macOS re-downloads the Aerial over our loop → guard puts the loop back, new file becomes the backup.
        XCTAssertFalse(try ls.reapplyIfReplaced(), "nothing to do while our loop is in place")
        // A partial (unplayable) re-download must NOT replace the good backup.
        let partial = Data("APPLE-PARTIAL-DOWNLOAD".utf8)
        try FileManager.default.removeItem(at: ls.video(id))
        try partial.write(to: ls.video(id))
        XCTAssertTrue(try ls.reapplyIfReplaced())
        XCTAssertEqual(try Data(contentsOf: ls.video(id)), Data("HALCYON-2".utf8), "loop put back")
        XCTAssertEqual(try Data(contentsOf: ls.backup(id)), original, "good backup kept")
        let redownload = original

        XCTAssertEqual(try ls.restoreAll(), [id])
        XCTAssertEqual(try Data(contentsOf: ls.video(id)), redownload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ls.backup(id).path))
        XCTAssertFalse(try ls.reapplyIfReplaced(), "restore clears the guard record")
        XCTAssertThrowsError(try ls.install(loop: loop1, asAerial: "X"), "not downloaded")
    }
}

import AVFoundation
import XCTest
@testable import HalcyonCore

@MainActor
final class VideoRuntimeTests: XCTestCase {
    /// Writes a tiny 1-second H.264 clip (red → blue) so no binary fixtures live in the repo.
    private func makeVideoPack() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vid-\(UUID().uuidString).halcyon")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = #"{"id":"test-video","name":"Test Video","type":"video","entry":"loop.mov"}"#
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))

        let url = dir.appendingPathComponent("loop.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for f in 0..<10 {
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.005) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            CVPixelBufferLockBaseAddress(pb!, [])
            let base = CVPixelBufferGetBaseAddress(pb!)!.assumingMemoryBound(to: UInt8.self)
            let bpr = CVPixelBufferGetBytesPerRow(pb!)
            for y in 0..<64 { for x in 0..<64 {
                let p = base + y * bpr + x * 4
                p[0] = UInt8(f * 25); p[1] = 0; p[2] = UInt8(255 - f * 25); p[3] = 255   // BGRA
            } }
            CVPixelBufferUnlockBaseAddress(pb!, [])
            adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 10))
        }
        input.markAsFinished()
        let done = expectation(description: "write")
        writer.finishWriting { done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(writer.status, .completed)
        return dir
    }

    func testVideoPackLoadsPlaysPausesAndSnapshots() throws {
        let folder = try makeVideoPack()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pack = try WallpaperPack.load(from: folder)
        XCTAssertEqual(pack.manifest.type, .video)

        let runtime = try XCTUnwrap(try RuntimeFactory.shared.makeRuntime(for: pack, device: MTLCreateSystemDefaultDevice()!) as? VideoRuntime)
        runtime.setFrameBudget(30); XCTAssertTrue(runtime.isPlaying)
        runtime.setFrameBudget(0);  XCTAssertFalse(runtime.isPlaying, "0 fps must stop playback")

        let image = try runtime.renderStill(size: CGSize(width: 64, height: 64), time: 0.05, clicks: [])
        XCTAssertEqual(image.width, 64)
        runtime.detach()
    }

    func testMissingVideoFileIsRejected() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).halcyon")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"id":"v","name":"V","type":"video","entry":"nope.mov"}"#.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        XCTAssertThrowsError(try WallpaperPack.load(from: dir))
    }
}

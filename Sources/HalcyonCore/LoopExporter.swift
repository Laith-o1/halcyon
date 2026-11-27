import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Records a wallpaper into a seamless, muted HEVC loop (for the lock screen / Aerial route,
/// and as a cheap video version of heavy scenes).
///
/// Seamless loop: frames 0…N-1 come from runtime A. Over the last `crossfade` frames, A is
/// blended toward a second, identically-seeded runtime B that replays the *start* of the loop,
/// so frame N-1 flows straight into frame 0. Memory stays O(1) regardless of resolution.
@MainActor
public enum LoopExporter {
    public struct Options {
        public var size = CGSize(width: 3840, height: 2160)
        public var fps = 30
        public var seconds = 30.0
        public var crossfadeSeconds = 1.5
        public var bitrate = 14_000_000
        public init() {}
    }

    public static func export(make: () throws -> WallpaperRuntime, to url: URL, options o: Options,
                              progress: (Double) -> Void = { _ in }) throws {
        try? FileManager.default.removeItem(at: url)
        let w = Int(o.size.width), h = Int(o.size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: o.bitrate,
                AVVideoExpectedSourceFrameRateKey: o.fps,
                AVVideoMaxKeyFrameIntervalKey: o.fps * 2],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? PackError.invalid("cannot start writer") }
        writer.startSession(atSourceTime: .zero)

        let a = try make()
        let b = try make()
        let total = Int(o.seconds * Double(o.fps))
        let fade = min(Int(o.crossfadeSeconds * Double(o.fps)), total / 2)
        let dt = 1.0 / Double(o.fps)

        for i in 0..<total {
            let imgA = try a.renderFrame(size: o.size, time: Double(i) * dt, dt: dt)
            var imgB: CGImage?
            var mix = 0.0
            let fadeIndex = i - (total - fade)
            if fadeIndex >= 0 {
                imgB = try b.renderFrame(size: o.size, time: Double(fadeIndex) * dt, dt: dt)
                mix = Double(fadeIndex + 1) / Double(fade + 1)
            }
            while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.002) }
            guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? PackError.invalid("no pixel buffer pool") }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { throw PackError.invalid("pixel buffer") }
            try draw(imgA, imgB, mix: mix, into: buffer)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(o.fps))) else {
                throw writer.error ?? PackError.invalid("append failed at frame \(i)")
            }
            progress(Double(i + 1) / Double(total))
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        while sem.wait(timeout: .now()) == .timedOut { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard writer.status == .completed else { throw writer.error ?? PackError.invalid("export failed") }
        a.detach(); b.detach()
    }

    private static func draw(_ a: CGImage, _ b: CGImage?, mix: Double, into pb: CVPixelBuffer) throws {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else {
            throw PackError.invalid("pixel buffer context")
        }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(a, in: rect)
        if let b, mix > 0 {
            ctx.setAlpha(mix)
            ctx.draw(b, in: rect)
        }
    }
}

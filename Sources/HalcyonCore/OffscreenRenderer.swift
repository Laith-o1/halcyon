import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Renders into a texture and reads it back as a CGImage. Used for previews,
/// the lock-screen still, and visual tests.
public enum OffscreenRenderer {
    /// GPU execution time of the most recent render, in seconds (from Metal timestamps).
    nonisolated(unsafe) public static var lastGPUTime: CFTimeInterval = 0

    public static func render(device: MTLDevice, queue: MTLCommandQueue, size: CGSize, depth: Bool = false,
                              encode: (MTLRenderCommandEncoder) -> Void) throws -> CGImage {
        let w = max(1, Int(size.width)), h = max(1, Int(size.height))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { throw PackError.invalid("offscreen texture") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        if depth {
            let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
            dd.usage = .renderTarget
            dd.storageMode = .private
            pass.depthAttachment.texture = device.makeTexture(descriptor: dd)
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .dontCare
        }
        guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw PackError.invalid("offscreen encoder")
        }
        encode(enc)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        lastGPUTime = cmd.gpuEndTime - cmd.gpuStartTime

        // Let CoreGraphics own the pixel memory. (Passing `&array` here would hand CGContext a
        // pointer that is only valid during the call: a use-after-free that crashes in release.)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue),
              let data = ctx.data else { throw PackError.invalid("offscreen readback") }
        tex.getBytes(data, bytesPerRow: ctx.bytesPerRow, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let image = ctx.makeImage() else { throw PackError.invalid("offscreen readback") }
        return image
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw PackError.invalid("cannot write \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw PackError.invalid("cannot write \(url.path)") }
    }
}

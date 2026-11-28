import Foundation
import Metal
import MetalKit
import QuartzCore

/// Uniforms every shader wallpaper receives. Layout must match `ShaderRuntime.header`.
struct ShaderUniforms {
    var resolution: SIMD2<Float> = .zero
    var mouse: SIMD2<Float> = SIMD2(0.5, 0.5)
    var time: Float = 0
    var clickCount: Int32 = 0
    var pad: SIMD2<Float> = .zero
    /// xy = click position (0…1, top-left origin), z = time of click, w = unused.
    var clicks: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                 SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) =
        (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    /// Up to 16 settings values, in manifest order.
    var params: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    /// x = local time of day (0…1, 0.5 = noon), y = day of year (0…1), z/w reserved.
    var env: SIMD4<Float> = .zero
}

/// Local time of day as 0…1 (0.5 = noon) and day of year as 0…1.
func environmentNow(_ date: Date = Date()) -> SIMD4<Float> {
    let cal = Calendar.current
    let c = cal.dateComponents([.hour, .minute, .second], from: date)
    let h: Int = c.hour ?? 0, m: Int = c.minute ?? 0, sec: Int = c.second ?? 0
    let secs = Double(h * 3600 + m * 60 + sec)
    let doy = Double(cal.ordinality(of: .day, in: .year, for: date) ?? 1)
    return SIMD4(Float(secs / 86400), Float(doy / 366), 0, 0)
}

/// Runs a data-only shader pack. The pack's `.metal` file defines:
///
///     float4 wallpaper(float2 uv, constant HalcyonUniforms& u)
///
/// where `uv` is 0…1 with (0,0) at the top-left. The engine adds the vertex stage and uniforms,
/// so a wallpaper is a single function and needs no build step.
@MainActor
public final class ShaderRuntime: NSObject, WallpaperRuntime, MTKViewDelegate {
    static let header = """
    #include <metal_stdlib>
    using namespace metal;
    struct HalcyonUniforms {
        float2 resolution;
        float2 mouse;
        float time;
        int clickCount;
        float2 _pad;
        float4 clicks[8];
        float4 params[4];
        float4 env;          // x: time of day 0…1 (0.5 = noon), y: day of year 0…1, z: music level 0…1, w: beat pulse 0…1
    };
    inline float param(constant HalcyonUniforms& u, int i) { return u.params[i / 4][i % 4]; }
    struct HalcyonVOut { float4 position [[position]]; float2 uv; };
    vertex HalcyonVOut halcyon_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        HalcyonVOut o; o.position = float4(p * 2.0 - 1.0, 0.0, 1.0); o.uv = float2(p.x, 1.0 - p.y);
        return o;
    }
    float4 wallpaper(float2 uv, constant HalcyonUniforms& u);
    fragment float4 halcyon_fragment(HalcyonVOut in [[stage_in]], constant HalcyonUniforms& u [[buffer(0)]]) {
        return wallpaper(in.uv, u);
    }
    #line 1
    """

    private let pack: WallpaperPack
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var uniforms = ShaderUniforms()
    private var clickRing: [SIMD4<Float>] = []
    /// Stills/tests: force the time of day (0…1) instead of the clock.
    public var timeOfDayOverride: Float?
    private let start = CACurrentMediaTime()

    public init(pack: WallpaperPack, device: MTLDevice) throws {
        self.pack = pack
        self.device = device
        guard let q = device.makeCommandQueue() else { throw PackError.invalid("no Metal command queue") }
        self.queue = q
        let library = try device.makeLibrary(source: Self.header + "\n" + (try pack.entrySource()), options: nil)
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "halcyon_vertex")
        desc.fragmentFunction = library.makeFunction(name: "halcyon_fragment")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.pipeline = try device.makeRenderPipelineState(descriptor: desc)
        super.init()
        apply(settings: [:])
    }

    public func attach(to view: MTKView) throws {
        view.colorPixelFormat = .bgra8Unorm
        view.delegate = self
    }

    public func detach() {}

    public func setAudio(level: Float, beat: Bool) {
        uniforms.env.z = level
        if beat { uniforms.env.w = 1 }
    }

    public func handle(_ event: DesktopInputEvent) {
        switch event {
        case .move(let p):
            uniforms.mouse = p
        case .click(let p):
            uniforms.mouse = p
            clickRing.append(SIMD4(p.x, p.y, now(), 0))
            if clickRing.count > 8 { clickRing.removeFirst(clickRing.count - 8) }
            withUnsafeMutableBytes(of: &uniforms.clicks) { raw in
                let buf = raw.bindMemory(to: SIMD4<Float>.self)
                for i in 0..<8 { buf[i] = i < clickRing.count ? clickRing[i] : .zero }
            }
            uniforms.clickCount = Int32(clickRing.count)
        }
    }

    public func apply(settings: [String: Double]) {
        withUnsafeMutableBytes(of: &uniforms.params) { raw in
            let buf = raw.bindMemory(to: Float.self)
            for (i, spec) in pack.manifest.settings.prefix(16).enumerated() {
                buf[i] = Float(settings[spec.key] ?? spec.defaultValue)
            }
        }
    }

    private func now() -> Float { Float(CACurrentMediaTime() - start) }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage {
        var u = uniforms
        u.time = Float(time)
        if let override = timeOfDayOverride { u.env = SIMD4(override, 0.5, 0, 0) } else { u.env = environmentNow() }
        u.resolution = SIMD2(Float(size.width), Float(size.height))
        let ring = clicks.suffix(8).map { SIMD4<Float>($0.0.x, $0.0.y, Float(time - $0.1), 0) }
        withUnsafeMutableBytes(of: &u.clicks) { raw in
            let buf = raw.bindMemory(to: SIMD4<Float>.self)
            for i in 0..<8 { buf[i] = i < ring.count ? ring[i] : .zero }
        }
        u.clickCount = Int32(ring.count)
        return try OffscreenRenderer.render(device: device, queue: queue, size: size) { enc in
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentBytes(&u, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }

    public func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        uniforms.time = now()
        let audioEnv = SIMD2(uniforms.env.z, max(0, uniforms.env.w - 1.0 / 30.0 * 3))
        uniforms.env = environmentNow()
        uniforms.env.z = audioEnv.x; uniforms.env.w = audioEnv.y
        uniforms.resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}

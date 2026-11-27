import Foundation
import HalcyonCore
import Metal
import MetalKit
import QuartzCore
import simd

/// A real-time 3D spiral galaxy. Stars live in a static GPU buffer; orbital motion, perspective
/// and the click shockwave are all computed in the vertex shader from time, so the CPU only
/// updates ~100 bytes of uniforms per frame.
@MainActor
public final class GalaxyRuntime: NSObject, WallpaperRuntime, MTKViewDelegate {
    public static let sceneID = "galaxy"

    public static let manifest = WallpaperManifest(
        id: "galaxy", name: "Galaxy (3D)", version: "1.0.0", author: "Halcyon",
        type: .scene, entry: sceneID, interactive: ["click", "hover"], defaultFps: 30, renderScale: 1,
        settings: [
            SettingSpec(key: "stars", label: "Stars", kind: .slider, defaultValue: 16000, min: 4000, max: 30000),
            SettingSpec(key: "arms", label: "Spiral arms", kind: .slider, defaultValue: 3, min: 2, max: 6),
            SettingSpec(key: "spin", label: "Rotation speed", kind: .slider, defaultValue: 1, min: 0.1, max: 3),
            SettingSpec(key: "tilt", label: "Tilt", kind: .slider, defaultValue: 0.95, min: 0.2, max: 1.45),
        ])

    public static func register(in registry: WallpaperRegistry) {
        RuntimeFactory.shared.registerScene(sceneID) { _, device in try GalaxyRuntime(device: device) }
        registry.registerBuiltIn(WallpaperPack(manifest: manifest))
    }

    /// 32 bytes; must match `Star` in GalaxyShaders (packed_float3 color).
    struct Star { var r: Float; var theta: Float; var y: Float; var size: Float
                  var cr: Float; var cg: Float; var cb: Float; var twinkle: Float }

    struct Uniforms {
        var viewProj: simd_float4x4 = matrix_identity_float4x4
        var camPos: SIMD4<Float> = .zero
        var resolution: SIMD2<Float> = .zero
        var time: Float = 0
        var spin: Float = 1
        var pointScale: Float = 1
        var shockCount: Int32 = 0
        var pad: SIMD2<Float> = .zero
        var shocks: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero) // x,z,time
        var coreScreen: SIMD4<Float> = .zero    // xy = projected core (uv), z = visible
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let starPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private var starBuffer: MTLBuffer?
    private var starCount = 0
    private var arms = 3
    private var tilt: Float = 0.95
    private var u = Uniforms()
    private let start = CACurrentMediaTime()
    private var mouse = SIMD2<Float>(0.5, 0.5)
    private var smoothMouse = SIMD2<Float>(0.5, 0.5)
    private var shocks: [SIMD4<Float>] = []
    private var aspect: Float = 1.6

    public init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw PackError.invalid("no Metal command queue") }
        queue = q
        let lib = try device.makeLibrary(source: GalaxyShaders.source, options: nil)

        let sky = MTLRenderPipelineDescriptor()
        sky.vertexFunction = lib.makeFunction(name: "sky_vertex")
        sky.fragmentFunction = lib.makeFunction(name: "sky_fragment")
        sky.colorAttachments[0].pixelFormat = .bgra8Unorm
        skyPipeline = try device.makeRenderPipelineState(descriptor: sky)

        let st = MTLRenderPipelineDescriptor()
        st.vertexFunction = lib.makeFunction(name: "star_vertex")
        st.fragmentFunction = lib.makeFunction(name: "star_fragment")
        let ca = st.colorAttachments[0]!
        ca.pixelFormat = .bgra8Unorm
        ca.isBlendingEnabled = true                     // additive light
        ca.sourceRGBBlendFactor = .one; ca.destinationRGBBlendFactor = .one
        ca.sourceAlphaBlendFactor = .one; ca.destinationAlphaBlendFactor = .one
        starPipeline = try device.makeRenderPipelineState(descriptor: st)
        super.init()
        apply(settings: [:])
    }

    // MARK: stars

    private func buildStars(count: Int, arms: Int) {
        var rng = SplitMix64(seed: 2026)
        var stars: [Star] = []
        stars.reserveCapacity(count)
        func gauss() -> Float { let a = max(rng.float(0, 1), 1e-6), b = rng.float(0, 1); return sqrt(-2 * log(a)) * cos(2 * .pi * b) }
        for i in 0..<count {
            let isHalo = i % 14 == 0
            let r: Float = isHalo ? rng.float(0.05, 2.4) : pow(rng.float(0, 1), 1.6) * 1.9 + 0.03
            let arm = Float(Int(rng.next() % UInt64(arms)))
            // Logarithmic-ish spiral: angle grows with radius, plus scatter that shrinks with radius.
            let theta = arm * 2 * .pi / Float(arms) + log(r + 0.2) * 2.2 + gauss() * (0.10 / (r + 0.2) + 0.06)
            let y = gauss() * (isHalo ? 0.25 : 0.035 + 0.05 * exp(-r * 2.5))
            let warm = SIMD3<Float>(1.0, 0.78, 0.52), cool = SIMD3<Float>(0.62, 0.78, 1.0), pink = SIMD3<Float>(1.0, 0.55, 0.75)
            let t = min(1, r / 1.6)
            var color = warm * (1 - t) + cool * t
            if rng.float(0, 1) < 0.04 { color = pink }           // star-forming regions
            let size = isHalo ? rng.float(0.4, 0.8) : rng.float(0.4, 1.3) * (r < 0.3 ? 1.5 : 1)
            stars.append(Star(r: r, theta: isHalo ? rng.float(0, 6.28) : theta, y: y, size: size,
                              cr: color.x, cg: color.y, cb: color.z, twinkle: rng.float(0, 6.28)))
        }
        starBuffer = device.makeBuffer(bytes: stars, length: MemoryLayout<Star>.stride * stars.count, options: .storageModeShared)
        starCount = stars.count
    }

    // MARK: WallpaperRuntime

    public func attach(to view: MTKView) throws {
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.delegate = self
    }

    public func detach() {}

    public func handle(_ event: DesktopInputEvent) {
        switch event {
        case .move(let p): mouse = p
        case .click(let p):
            mouse = p
            if let hit = planeHit(uv: p) {
                shocks.append(SIMD4(hit.x, hit.y, now(), 0))
                if shocks.count > 4 { shocks.removeFirst() }
            }
        }
    }

    public func apply(settings: [String: Double]) {
        func v(_ k: String) -> Float { Float(settings[k] ?? Self.manifest.settings.first { $0.key == k }!.defaultValue) }
        let count = Int(v("stars")), a = Int(v("arms").rounded())
        if count != starCount || a != arms || starBuffer == nil { arms = a; buildStars(count: count, arms: a) }
        u.spin = v("spin")
        tilt = v("tilt")
    }

    public func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage {
        aspect = Float(size.width / size.height)
        var uu = makeUniforms(time: Float(time), size: size, mouse: SIMD2(0.5, 0.5))
        let list = clicks.suffix(4).compactMap { c in planeHit(uv: c.0, time: Float(time)).map { SIMD4($0.x, $0.y, Float(time - c.1), 0) } }
        setShocks(&uu, list)
        return try OffscreenRenderer.render(device: device, queue: queue, size: size) { enc in self.encode(enc, &uu) }
    }

    // MARK: drawing

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if size.height > 0 { aspect = Float(size.width / size.height) }
    }

    public func draw(in view: MTKView) {
        let size = view.drawableSize
        if size.height > 0 { aspect = Float(size.width / size.height) }
        smoothMouse += (mouse - smoothMouse) * 0.08
        let t = now()
        u = makeUniforms(time: t, size: size, mouse: smoothMouse)
        shocks.removeAll { t - $0.z > 6 }
        setShocks(&u, shocks)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(enc, &u)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    private func encode(_ enc: MTLRenderCommandEncoder, _ uu: inout Uniforms) {
        enc.setRenderPipelineState(skyPipeline)
        enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        guard let starBuffer else { return }
        enc.setRenderPipelineState(starPipeline)
        enc.setVertexBuffer(starBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 1)
        enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: starCount)
    }

    // MARK: camera

    private func camera(time t: Float, mouse m: SIMD2<Float>) -> (eye: SIMD3<Float>, viewProj: simd_float4x4) {
        let yaw = t * 0.015 + (m.x - 0.5) * 0.5
        let pitch = min(1.5, max(0.15, tilt + (m.y - 0.5) * 0.25))
        let dist: Float = 3.4
        let eye = SIMD3<Float>(dist * cos(pitch) * sin(yaw), dist * sin(pitch), dist * cos(pitch) * cos(yaw))
        let view = lookAt(eye: eye, center: .zero, up: SIMD3(0, 1, 0))
        let proj = perspective(fovy: 0.9, aspect: aspect, near: 0.05, far: 50)
        return (eye, proj * view)
    }

    private func makeUniforms(time t: Float, size: CGSize, mouse m: SIMD2<Float>) -> Uniforms {
        var uu = u
        let cam = camera(time: t, mouse: m)
        uu.viewProj = cam.viewProj
        uu.camPos = SIMD4(cam.eye, 0)
        uu.time = t
        uu.resolution = SIMD2(Float(size.width), Float(size.height))
        uu.pointScale = Float(size.height) / 1117
        let c = cam.viewProj * SIMD4<Float>(0, 0, 0, 1)
        uu.coreScreen = SIMD4(c.x / c.w * 0.5 + 0.5, 0.5 - c.y / c.w * 0.5, c.w > 0 ? 1 : 0, 0)
        return uu
    }

    /// Where a click ray hits the galaxy plane (y = 0), in plane coordinates (x, z).
    private func planeHit(uv: SIMD2<Float>, time: Float? = nil) -> SIMD2<Float>? {
        let cam = camera(time: time ?? now(), mouse: smoothMouse)
        let inv = cam.viewProj.inverse
        let ndc = SIMD2<Float>(uv.x * 2 - 1, 1 - uv.y * 2)
        var near = inv * SIMD4(ndc.x, ndc.y, 0, 1); near /= near.w
        var far = inv * SIMD4(ndc.x, ndc.y, 1, 1); far /= far.w
        let dir = SIMD3(far.x - near.x, far.y - near.y, far.z - near.z)
        guard abs(dir.y) > 1e-5 else { return nil }
        let s = -near.y / dir.y
        guard s > 0 else { return nil }
        return SIMD2(near.x + dir.x * s, near.z + dir.z * s)
    }

    private func setShocks(_ uu: inout Uniforms, _ list: [SIMD4<Float>]) {
        withUnsafeMutableBytes(of: &uu.shocks) { raw in
            let b = raw.bindMemory(to: SIMD4<Float>.self)
            for i in 0..<4 { b[i] = i < list.count ? list[i] : .zero }
        }
        uu.shockCount = Int32(min(list.count, 4))
    }

    private func now() -> Float { Float(CACurrentMediaTime() - start) }
}

// MARK: - matrix helpers

func perspective(fovy: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1 / tan(fovy * 0.5), x = y / aspect, z = far / (near - far)
    return simd_float4x4(columns: (SIMD4(x, 0, 0, 0), SIMD4(0, y, 0, 0), SIMD4(0, 0, z, -1), SIMD4(0, 0, z * near, 0)))
}

func lookAt(eye: SIMD3<Float>, center: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
    let f = simd_normalize(center - eye), s = simd_normalize(simd_cross(f, up)), u = simd_cross(s, f)
    return simd_float4x4(columns: (SIMD4(s.x, u.x, -f.x, 0), SIMD4(s.y, u.y, -f.y, 0), SIMD4(s.z, u.z, -f.z, 0),
                                   SIMD4(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)))
}

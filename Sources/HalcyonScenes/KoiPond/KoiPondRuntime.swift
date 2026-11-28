import Foundation
import HalcyonCore
import Metal
import MetalKit
import QuartzCore

struct PondUniforms {
    var resolution: SIMD2<Float> = .zero
    var aspect: Float = 1.6
    var time: Float = 0
    var clickCount: Int32 = 0
    var rippleK: Float = 1
    var waterSpeed: Float = 0.6
    var pixel: Float = 6
    var clicks: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                 SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) =
        (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
}

struct Sprite {
    var pos: SIMD2<Float>
    var dir: SIMD2<Float>
    var len: Float
    var bend: Float
    var phase: Float
    var kind: Float
    var seed: Float
    var alpha: Float = 1
    var pad: SIMD2<Float> = .zero
}

/// The koi pond: caustic water and pixel-art koi that always swim. When music plays (or you click)
/// a ring appears and every fish circles it, evenly spaced, faster with louder music, flicking on beats.
@MainActor
public final class KoiPondRuntime: NSObject, WallpaperRuntime, MTKViewDelegate {
    public static let sceneID = "koi-pond"

    public static let manifest = WallpaperManifest(
        id: "koi-pond", name: "Koi Pond", version: "1.0.0", author: "Halcyon",
        type: .scene, entry: sceneID, interactive: ["click", "audio"], defaultFps: 30,
        settings: [
            SettingSpec(key: "koi", label: "Koi", kind: .slider, defaultValue: 12, min: 3, max: 20),
            SettingSpec(key: "swim", label: "Swim speed", kind: .slider, defaultValue: 1, min: 0.3, max: 2),
            SettingSpec(key: "water", label: "Water speed", kind: .slider, defaultValue: 0.6, min: 0.1, max: 1.5),
            SettingSpec(key: "music", label: "Dance to music", kind: .toggle, defaultValue: 1),
            SettingSpec(key: "circle", label: "Circle size", kind: .slider, defaultValue: 0.34, min: 0.2, max: 0.45),
            SettingSpec(key: "pads", label: "Lily pads", kind: .slider, defaultValue: 4, min: 0, max: 8),
            SettingSpec(key: "pixel", label: "Pixel size", kind: .slider, defaultValue: 3, min: 1.5, max: 6),
            SettingSpec(key: "petals", label: "Petals", kind: .slider, defaultValue: 8, min: 0, max: 24),
            SettingSpec(key: "puffer", label: "Pufferfish", kind: .toggle, defaultValue: 1),
            SettingSpec(key: "turtle", label: "Turtle", kind: .toggle, defaultValue: 0),
        ])

    /// Register with the engine. Call once at app launch.
    public static func register(in registry: WallpaperRegistry) {
        RuntimeFactory.shared.registerScene(sceneID) { _, device in
            if let seed = RuntimeFactory.shared.sceneSeed { return try KoiPondRuntime(device: device, seed: seed) }
            return try KoiPondRuntime(device: device)
        }
        registry.registerBuiltIn(WallpaperPack(manifest: manifest))
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let waterPipeline: MTLRenderPipelineState
    private let spritePipeline: MTLRenderPipelineState
    private let copyPipeline: MTLRenderPipelineState
    /// Water is re-rendered at 15 Hz into this texture (every frame while a ripple animates);
    /// fish are drawn over it every frame. Roughly halves the scene's GPU cost.
    private var waterTexture: MTLTexture?
    private var spriteBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var spriteRing = 0
    private var lastWaterTime: Float = -1
    static let waterInterval: Float = 1.0 / 15.0
    private var uniforms = PondUniforms()
    private var sim: KoiSimulation
    private let start = CACurrentMediaTime()
    private var lastFrame: CFTimeInterval?
    private var clicks: [SIMD4<Float>] = []
    private var pixelPoints: Float = 3
    private var backingScale: Float = 2

    public init(device: MTLDevice, seed: UInt64 = UInt64(Date().timeIntervalSince1970)) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw PackError.invalid("no Metal command queue") }
        queue = q
        let lib = try device.makeLibrary(source: KoiPondShaders.source, options: nil)

        let w = MTLRenderPipelineDescriptor()
        w.vertexFunction = lib.makeFunction(name: "pond_vertex")
        w.fragmentFunction = lib.makeFunction(name: "water_fragment")
        w.colorAttachments[0].pixelFormat = .bgra8Unorm
        waterPipeline = try device.makeRenderPipelineState(descriptor: w)

        let s = MTLRenderPipelineDescriptor()
        s.vertexFunction = lib.makeFunction(name: "sprite_vertex")
        s.fragmentFunction = lib.makeFunction(name: "sprite_fragment")
        let ca = s.colorAttachments[0]!
        ca.pixelFormat = .bgra8Unorm
        ca.isBlendingEnabled = true
        ca.sourceRGBBlendFactor = .one                 // premultiplied alpha
        ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
        ca.sourceAlphaBlendFactor = .one
        ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        spritePipeline = try device.makeRenderPipelineState(descriptor: s)

        let c = MTLRenderPipelineDescriptor()
        c.vertexFunction = lib.makeFunction(name: "pond_vertex")
        c.fragmentFunction = lib.makeFunction(name: "copy_fragment")
        c.colorAttachments[0].pixelFormat = .bgra8Unorm
        copyPipeline = try device.makeRenderPipelineState(descriptor: c)

        sim = KoiSimulation(aspect: 1.6, seed: seed)
        super.init()
        apply(settings: [:])
    }

    // MARK: WallpaperRuntime

    public func attach(to view: MTKView) throws {
        view.colorPixelFormat = .bgra8Unorm
        view.delegate = self
        let size = view.drawableSize
        if size.width > 0, size.height > 0 { sim.setAspect(Float(size.width / size.height)) }
        backingScale = Self.pixelsPerPoint(view)
    }

    /// Drawable pixels per point (honours the engine's render scale, not just the display's).
    static func pixelsPerPoint(_ view: MTKView) -> Float {
        view.bounds.height > 0 ? Float(view.drawableSize.height / view.bounds.height) : 1
    }

    public func detach() {}

    public func handle(_ event: DesktopInputEvent) {
        guard case .click(let uv) = event else { return }
        let p = SIMD2<Float>(uv.x * sim.aspect, uv.y)
        ringCenter = p
        sim.ripple(at: p, time: now(), radius: circleRadius)
    }

    // MARK: Music

    /// Current circle (tests/diagnostics).
    var debugCircle: KoiSimulation.Ripple? { sim.ripple }

    private var musicEnabled = true
    private var circleRadius: Float = 0.34
    private var ringCenter: SIMD2<Float>?
    private var loudSince: Float?
    private var quietSince: Float?

    /// Loudness 0…1 and whether a beat just happened, from the engine's audio monitor.
    public func setAudio(level: Float, beat: Bool) {
        guard musicEnabled else { sim.audioLevel = 0; return }
        sim.audioLevel += (level - sim.audioLevel) * 0.3
        if beat { sim.beat = 1 }
        let t = now()
        if level > 0.04 {
            quietSince = nil
            if loudSince == nil { loudSince = t }
            // ~1 s of music starts (or revives) the circle in the middle of the pond.
            let idle = sim.ripple == nil || sim.ripple.map { sim.dispersing($0, at: t) != nil } == true
            if let since = loudSince, t - since > 0.8, idle {
                sim.ripple(at: ringCenter ?? SIMD2(sim.aspect / 2, 0.5), time: t, radius: circleRadius, sustained: true)
            }
        } else if level < 0.02 {
            loudSince = nil
            if quietSince == nil { quietSince = t }
            if let since = quietSince, t - since > 3 { sim.endSustained(at: t) }   // music stopped
        }
    }

    public func apply(settings: [String: Double]) {
        func v(_ k: String) -> Float {
            Float(settings[k] ?? Self.manifest.settings.first { $0.key == k }!.defaultValue)
        }
        sim.setKoiCount(Int(v("koi").rounded()))
        sim.setPadCount(Int(v("pads").rounded()))
        sim.swimSpeed = v("swim")
        uniforms.waterSpeed = v("water")
        uniforms.rippleK = 0
        musicEnabled = v("music") >= 0.5
        circleRadius = v("circle")
        sim.setPuffer(v("puffer") >= 0.5)
        pixelPoints = v("pixel")
        sim.setPetalCount(Int(v("petals").rounded()))
        sim.setTurtle(v("turtle") >= 0.5)
    }

    public func renderStill(size: CGSize, time: Double, clicks extra: [(SIMD2<Float>, Double)]) throws -> CGImage {
        sim.setAspect(Float(size.width / size.height))
        var u = uniforms
        u.time = Float(time)
        u.resolution = SIMD2(Float(size.width), Float(size.height))
        u.aspect = sim.aspect
        u.pixel = pixelPoints * 2 * Float(size.height) / 2234   // same look as on a 2x display at any still size
        setClicks(&u, [])
        // Simulate up to `time` so the still shows fish reacting to the clicks.
        let ring = extra.suffix(8).map { SIMD4<Float>($0.0.x * sim.aspect, $0.0.y, Float(time - $0.1), 0) }
        let lead = Float(extra.map(\.1).max() ?? 0)
        let dt: Float = 1.0 / 30.0
        var t = Float(time) - lead - 4
        while t < Float(time) {
            for c in ring where abs(c.z - t) < dt / 2 { sim.ripple(at: SIMD2(c.x, c.y), time: c.z, radius: circleRadius) }
            sim.step(dt: dt, time: t)
            t += dt
        }
        let sprites = sim.sprites()
        return try OffscreenRenderer.render(device: device, queue: queue, size: size) { enc in
            self.encode(enc, uniforms: &u, sprites: sprites)
        }
    }

    public func renderFrame(size: CGSize, time: Double, dt: Double) throws -> CGImage {
        sim.setAspect(Float(size.width / size.height))
        sim.step(dt: Float(dt), time: Float(time))
        var u = uniforms
        u.time = Float(time)
        u.resolution = SIMD2(Float(size.width), Float(size.height))
        u.aspect = sim.aspect
        u.pixel = pixelPoints * Float(size.height) / 1117   // keep the on-screen pixel size at any export size
        setClicks(&u, [])
        let sprites = sim.sprites()
        return try OffscreenRenderer.render(device: device, queue: queue, size: size) { enc in
            self.encode(enc, uniforms: &u, sprites: sprites)
        }
    }

    // MARK: MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if size.width > 0, size.height > 0 { sim.setAspect(Float(size.width / size.height)) }
        backingScale = Self.pixelsPerPoint(view)
    }

    public func draw(in view: MTKView) {
        let t = CACurrentMediaTime()
        let dt = Float(min(t - (lastFrame ?? t), 0.1))   // clamp: no jumps after a long pause
        lastFrame = t
        let time = now()
        sim.step(dt: dt, time: time)

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }
        uniforms.time = time
        uniforms.resolution = SIMD2(Float(view.drawableSize.width), Float(view.drawableSize.height))
        uniforms.aspect = sim.aspect
        uniforms.pixel = pixelPoints * backingScale
        setClicks(&uniforms, [])

        // 1. Refresh the cached water at 15 Hz (the ring is a sprite, drawn every frame below).
        let tex = waterTarget(for: view.drawableSize)
        if let tex, time - lastWaterTime >= Self.waterInterval || lastWaterTime < 0 {
            let wp = MTLRenderPassDescriptor()
            wp.colorAttachments[0].texture = tex
            wp.colorAttachments[0].loadAction = .dontCare
            wp.colorAttachments[0].storeAction = .store
            if let we = cmd.makeRenderCommandEncoder(descriptor: wp) {
                we.setRenderPipelineState(waterPipeline)
                we.setFragmentBytes(&uniforms, length: MemoryLayout<PondUniforms>.stride, index: 0)
                we.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                we.endEncoding()
                lastWaterTime = time
            }
        }

        // 2. Composite water + sprites into the drawable.
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        let sprites = sim.sprites()
        if let tex {
            enc.setRenderPipelineState(copyPipeline)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encodeSprites(enc, uniforms: &uniforms, sprites: sprites)
        } else {
            encode(enc, uniforms: &uniforms, sprites: sprites)
        }
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    // MARK: Drawing

    private func waterTarget(for size: CGSize) -> MTLTexture? {
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0 else { return nil }
        if let t = waterTexture, t.width == w, t.height == h { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        waterTexture = device.makeTexture(descriptor: d)
        lastWaterTime = -1
        return waterTexture
    }

    private func encode(_ enc: MTLRenderCommandEncoder, uniforms u: inout PondUniforms, sprites: [Sprite]) {
        enc.setRenderPipelineState(waterPipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encodeSprites(enc, uniforms: &u, sprites: sprites)
    }

    private func encodeSprites(_ enc: MTLRenderCommandEncoder, uniforms u: inout PondUniforms, sprites: [Sprite]) {
        guard !sprites.isEmpty else { return }
        enc.setRenderPipelineState(spritePipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<PondUniforms>.stride, index: 0)
        sprites.withUnsafeBytes { raw in
            if raw.count <= 4096 {
                enc.setVertexBytes(raw.baseAddress!, length: raw.count, index: 1)
            } else {
                // Larger draw lists go through a small ring of reusable shared buffers.
                spriteRing = (spriteRing + 1) % 3
                if spriteBuffers[spriteRing].map({ $0.length < raw.count }) ?? true {
                    spriteBuffers[spriteRing] = device.makeBuffer(length: max(raw.count, 8192), options: .storageModeShared)
                }
                guard let buf = spriteBuffers[spriteRing] else { return }
                buf.contents().copyMemory(from: raw.baseAddress!, byteCount: raw.count)
                enc.setVertexBuffer(buf, offset: 0, index: 1)
            }
        }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: sprites.count)
    }

    private func setClicks(_ u: inout PondUniforms, _ list: [SIMD4<Float>]) {
        withUnsafeMutableBytes(of: &u.clicks) { raw in
            let buf = raw.bindMemory(to: SIMD4<Float>.self)
            for i in 0..<8 { buf[i] = i < list.count ? list[i] : .zero }
        }
        u.clickCount = Int32(min(list.count, 8))
    }

    private func now() -> Float { Float(CACurrentMediaTime() - start) }
}

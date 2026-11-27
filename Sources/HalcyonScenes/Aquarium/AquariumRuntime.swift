import Foundation
import HalcyonCore
import Metal
import MetalKit
import QuartzCore
import simd

/// A real 3D aquarium: instanced low-poly fish (generated mesh, swim wave in the vertex shader),
/// depth-buffered, lit and fogged; sand floor with caustics, light shafts, kelp, bubbles.
/// Click drops food that sinks; fish chase it and eat it.
@MainActor
public final class AquariumRuntime: NSObject, WallpaperRuntime, MTKViewDelegate {
    public static let sceneID = "aquarium"

    public static let manifest = WallpaperManifest(
        id: "aquarium", name: "Aquarium (3D)", version: "1.0.0", author: "Halcyon",
        type: .scene, entry: sceneID, interactive: ["click", "hover"], defaultFps: 30, renderScale: 1,
        settings: [
            SettingSpec(key: "fish", label: "Fish", kind: .slider, defaultValue: 16, min: 4, max: 40),
            SettingSpec(key: "speed", label: "Swim speed", kind: .slider, defaultValue: 1, min: 0.3, max: 2),
            SettingSpec(key: "bubbles", label: "Bubbles", kind: .toggle, defaultValue: 1),
            SettingSpec(key: "murk", label: "Water clarity", kind: .slider, defaultValue: 0.5, min: 0, max: 1),
        ])

    public static func register(in registry: WallpaperRegistry) {
        RuntimeFactory.shared.registerScene(sceneID) { _, device in
            try AquariumRuntime(device: device, seed: RuntimeFactory.shared.sceneSeed ?? UInt64(Date().timeIntervalSince1970))
        }
        registry.registerBuiltIn(WallpaperPack(manifest: manifest))
    }

    // GPU layouts (must match AquariumShaders).
    struct Vertex { var px, py, pz, nx, ny, nz, part: Float }                         // 28 B
    struct Instance { var posScale: SIMD4<Float>; var dirPhase: SIMD4<Float>; var color: SIMD4<Float> }  // 48 B
    struct Particle { var x, y, z, kind: Float }                                      // 16 B
    struct Uniforms {
        var viewProj = matrix_identity_float4x4
        var invViewProj = matrix_identity_float4x4
        var camPos = SIMD4<Float>(0, 0, 3, 1)
        var resolution = SIMD2<Float>(1, 1)
        var time: Float = 0
        var fogDensity: Float = 0.18
    }

    struct Fish {
        var pos: SIMD3<Float>; var vel: SIMD3<Float>; var phase: Float; var scale: Float
        var color: SIMD3<Float>; var pattern: Float; var seed: Float; var target: SIMD3<Float>
    }

    static let bounds = (min: SIMD3<Float>(-1.9, -0.65, -1.3), max: SIMD3<Float>(1.9, 0.7, 0.7))

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let bgPipeline: MTLRenderPipelineState
    private let fishPipeline: MTLRenderPipelineState
    private let particlePipeline: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthRead: MTLDepthStencilState
    private let depthOff: MTLDepthStencilState
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    private var instanceBuffers: [MTLBuffer?] = [nil, nil, nil]
    private var ring = 0

    private(set) var fish: [Fish] = []
    private(set) var food: [SIMD3<Float>] = []
    private var foodAge: [Float] = []
    private var bubbles: [SIMD3<Float>] = []
    private var rng: SplitMix64
    private var swimSpeed: Float = 1
    private var showBubbles = true
    private var u = Uniforms()
    private var aspect: Float = 1.6
    private var mouse = SIMD2<Float>(0.5, 0.5), smoothMouse = SIMD2<Float>(0.5, 0.5)
    private let start = CACurrentMediaTime()
    private var last: CFTimeInterval?

    public init(device: MTLDevice, seed: UInt64) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw PackError.invalid("no Metal command queue") }
        queue = q
        rng = SplitMix64(seed: seed)
        let lib = try device.makeLibrary(source: AquariumShaders.source, options: nil)

        func pipeline(_ vfn: String, _ ffn: String, blend: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vfn)
            d.fragmentFunction = lib.makeFunction(name: ffn)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.depthAttachmentPixelFormat = .depth32Float
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        bgPipeline = try pipeline("bg_vertex", "bg_fragment", blend: false)
        fishPipeline = try pipeline("fish_vertex", "fish_fragment", blend: true)
        particlePipeline = try pipeline("particle_vertex", "particle_fragment", blend: true)

        func depth(_ cmp: MTLCompareFunction, write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = cmp; d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthWrite = depth(.less, write: true)
        depthRead = depth(.less, write: false)
        depthOff = depth(.always, write: false)

        let (verts, idx) = Self.makeFishMesh()
        vertexBuffer = device.makeBuffer(bytes: verts, length: MemoryLayout<Vertex>.stride * verts.count, options: .storageModeShared)!
        indexBuffer = device.makeBuffer(bytes: idx, length: MemoryLayout<UInt16>.stride * idx.count, options: .storageModeShared)!
        indexCount = idx.count
        super.init()
        apply(settings: [:])
    }

    // MARK: mesh

    /// A fish body lofted along x (nose +0.5, tail root -0.3) with tail and dorsal fins.
    static func makeFishMesh() -> ([Vertex], [UInt16]) {
        var v: [Vertex] = [], idx: [UInt16] = []
        let rings = 14, seg = 10
        for i in 0..<rings {
            let t = Float(i) / Float(rings - 1)
            let x = -0.30 + 0.80 * t
            let s = sin(Float.pi * pow(t, 0.8))
            let h = 0.03 + 0.17 * pow(max(s, 0), 0.7)       // half height
            let w = 0.012 + 0.07 * pow(max(s, 0), 0.8)      // half width (fish are flat)
            for j in 0..<seg {
                let a = Float(j) / Float(seg) * 2 * .pi
                let y = cos(a) * h, z = sin(a) * w
                let n = simd_normalize(SIMD3<Float>(0, cos(a) / h, sin(a) / w))
                v.append(Vertex(px: x, py: y, pz: z, nx: n.x, ny: n.y, nz: n.z, part: 0))
            }
        }
        for i in 0..<(rings - 1) {
            for j in 0..<seg {
                let a = UInt16(i * seg + j), b = UInt16(i * seg + (j + 1) % seg)
                let c = UInt16((i + 1) * seg + j), d = UInt16((i + 1) * seg + (j + 1) % seg)
                idx += [a, c, b, b, c, d]
            }
        }
        // Nose cap.
        let nose = UInt16(v.count)
        v.append(Vertex(px: 0.52, py: 0, pz: 0, nx: 1, ny: 0, nz: 0, part: 0))
        let lastRing = (rings - 1) * seg
        for j in 0..<seg { idx += [UInt16(lastRing + j), nose, UInt16(lastRing + (j + 1) % seg)] }
        // Fins (double-sided; culling is off).
        func tri(_ p: [SIMD3<Float>]) {
            let base = UInt16(v.count)
            for q in p { v.append(Vertex(px: q.x, py: q.y, pz: q.z, nx: 0, ny: 0, nz: 1, part: 1)) }
            idx += [base, base + 1, base + 2]
        }
        tri([SIMD3(-0.28, 0, 0), SIMD3(-0.56, 0.20, 0), SIMD3(-0.48, 0, 0)])          // tail top
        tri([SIMD3(-0.28, 0, 0), SIMD3(-0.48, 0, 0), SIMD3(-0.56, -0.20, 0)])         // tail bottom
        tri([SIMD3(0.10, 0.18, 0), SIMD3(-0.18, 0.30, 0), SIMD3(-0.20, 0.12, 0)])     // dorsal
        tri([SIMD3(0.00, -0.15, 0), SIMD3(-0.16, -0.24, 0), SIMD3(-0.18, -0.10, 0)])  // anal
        return (v, idx)
    }

    // MARK: fish population

    private func setFishCount(_ n: Int) {
        let n = max(0, min(n, 40))
        while fish.count > n { fish.removeLast() }
        let species: [(SIMD3<Float>, Float, ClosedRange<Float>)] = [
            (SIMD3(0.15, 0.35, 0.85), 1, 0.16...0.20),   // neon
            (SIMD3(0.92, 0.80, 0.40), 2, 0.30...0.38),   // angelfish
            (SIMD3(1.00, 0.45, 0.10), 2, 0.22...0.28),   // orange barred
            (SIMD3(1.00, 0.85, 0.15), 0, 0.26...0.32),   // yellow tang
            (SIMD3(0.45, 0.70, 0.40), 3, 0.24...0.30),   // spotted
        ]
        while fish.count < n {
            let sp = species[fish.count % species.count]
            let p = randomPoint()
            fish.append(Fish(pos: p, vel: SIMD3(rng.float(-0.2, 0.2), 0, rng.float(-0.1, 0.1)), phase: rng.float(0, 6.28),
                             scale: rng.float(sp.2.lowerBound, sp.2.upperBound), color: sp.0, pattern: sp.1,
                             seed: rng.float(0, 1), target: randomPoint()))
        }
    }

    private func randomPoint() -> SIMD3<Float> {
        let b = Self.bounds
        return SIMD3(rng.float(b.min.x + 0.2, b.max.x - 0.2), rng.float(b.min.y + 0.15, b.max.y - 0.15), rng.float(b.min.z + 0.2, b.max.z - 0.2))
    }

    // MARK: simulation

    func step(dt: Float, time: Float) {
        guard dt > 0 else { return }
        let b = Self.bounds
        for i in fish.indices {
            var f = fish[i]
            var desired = f.target - f.pos
            var maxSpeed: Float = 0.22 + 0.12 * f.seed
            if simd_length(desired) < 0.2 { f.target = randomPoint() }

            // Chase the nearest food.
            if let (j, d) = food.enumerated().map({ ($0.offset, simd_length($0.element - f.pos)) }).min(by: { $0.1 < $1.1 }), d < 3 {
                desired = food[j] - f.pos
                maxSpeed = 0.55
                if d < 0.07 { food.remove(at: j); foodAge.remove(at: j) }   // eaten
            }
            // Separation.
            for k in fish.indices where k != i {
                let d = f.pos - fish[k].pos, l = simd_length(d)
                if l < 0.25, l > 1e-4 { desired += d / l * (0.25 - l) * 6 }
            }
            // Walls.
            let m: Float = 0.25
            for axis in 0..<3 {
                if f.pos[axis] < b.min[axis] + m { desired[axis] += (b.min[axis] + m - f.pos[axis]) * 12 }
                if f.pos[axis] > b.max[axis] - m { desired[axis] -= (f.pos[axis] - (b.max[axis] - m)) * 12 }
            }
            desired.y *= 0.5                                                  // fish mostly swim level
            let want = simd_length(desired) > 1e-4 ? simd_normalize(desired) * maxSpeed * swimSpeed : f.vel
            f.vel += (want - f.vel) * min(1, dt * 1.6)
            f.pos += f.vel * dt
            f.pos = simd_clamp(f.pos, b.min, b.max)
            f.phase += dt * (5 + simd_length(f.vel) * 18)
            fish[i] = f
        }
        // Food sinks to the floor and dissolves after a while.
        for i in food.indices.reversed() {
            food[i].y = max(-0.82, food[i].y - 0.07 * dt)
            food[i].x += sin(time * 1.3 + Float(i)) * 0.01 * dt
            foodAge[i] += dt
            if foodAge[i] > 25 { food.remove(at: i); foodAge.remove(at: i) }
        }
        // Bubbles: two streams near the floor.
        if showBubbles {
            if bubbles.isEmpty {
                for i in 0..<36 {
                    let src = i % 2 == 0 ? SIMD3<Float>(-1.2, -0.8, -0.9) : SIMD3<Float>(1.4, -0.8, -1.0)
                    bubbles.append(src + SIMD3(0, rng.float(0, 1.6), 0))
                }
            }
            for i in bubbles.indices {
                bubbles[i].y += (0.25 + 0.1 * Float(i % 5) / 5) * dt
                bubbles[i].x += sin(time * 3 + Float(i)) * 0.03 * dt
                if bubbles[i].y > 0.9 { bubbles[i].y = -0.82; bubbles[i].x = (i % 2 == 0 ? -1.2 : 1.4) + rng.float(-0.04, 0.04) }
            }
        } else { bubbles.removeAll() }
    }

    func dropFood(atUV uv: SIMD2<Float>) {
        // Ray through the click → hit the plane z = 0 → drop pellets from near the surface there.
        let inv = u.invViewProj
        let ndc = SIMD2<Float>(uv.x * 2 - 1, 1 - uv.y * 2)
        var a = inv * SIMD4(ndc.x, ndc.y, 0, 1); a /= a.w
        var bb = inv * SIMD4(ndc.x, ndc.y, 1, 1); bb /= bb.w
        let ro = SIMD3(a.x, a.y, a.z), rd = simd_normalize(SIMD3(bb.x, bb.y, bb.z) - ro)
        let t = abs(rd.z) > 1e-4 ? -ro.z / rd.z : 3
        let hit = ro + rd * t
        let x = max(Self.bounds.min.x, min(Self.bounds.max.x, hit.x))
        let y = max(-0.5, min(0.65, hit.y))
        for _ in 0..<6 {
            food.append(SIMD3(x + rng.float(-0.08, 0.08), y + rng.float(0, 0.08), rng.float(-0.15, 0.15)))
            foodAge.append(0)
        }
        if food.count > 36 { food.removeFirst(food.count - 36); foodAge.removeFirst(foodAge.count - 36) }
    }

    // MARK: camera & uniforms

    private func updateUniforms(size: CGSize, time: Float) {
        aspect = Float(size.width / max(size.height, 1))
        let m = smoothMouse - 0.5
        let eye = SIMD3<Float>(m.x * 0.5, 0.05 - m.y * 0.25, 3.3)
        let view = lookAt(eye: eye, center: SIMD3(0, -0.08, -0.2), up: SIMD3(0, 1, 0))
        let proj = perspective(fovy: 0.75, aspect: aspect, near: 0.1, far: 30)
        u.viewProj = proj * view
        u.invViewProj = u.viewProj.inverse
        u.camPos = SIMD4(eye, 1)
        u.resolution = SIMD2(Float(size.width), Float(size.height))
        u.time = time
    }

    // MARK: WallpaperRuntime

    public func attach(to view: MTKView) throws {
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.clearDepth = 1
        view.delegate = self
    }

    public func detach() {}

    public func handle(_ event: DesktopInputEvent) {
        switch event {
        case .move(let p): mouse = p
        case .click(let p): dropFood(atUV: p)
        }
    }

    public func apply(settings: [String: Double]) {
        func v(_ k: String) -> Float { Float(settings[k] ?? Self.manifest.settings.first { $0.key == k }!.defaultValue) }
        setFishCount(Int(v("fish").rounded()))
        swimSpeed = v("speed")
        showBubbles = v("bubbles") >= 0.5
        u.fogDensity = max(0.03, 0.30 - v("murk") * 0.24)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let dt = Float(min(now - (last ?? now), 0.1)); last = now
        smoothMouse += (mouse - smoothMouse) * 0.05
        let t = Float(now - start)
        updateUniforms(size: view.drawableSize, time: t)
        step(dt: dt, time: t)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(enc)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    public func renderStill(size: CGSize, time: Double, clicks: [(SIMD2<Float>, Double)]) throws -> CGImage {
        updateUniforms(size: size, time: Float(time))
        var t: Float = 0
        while t < 4 { step(dt: 1 / 30, time: t); t += 1 / 30 }               // settle the school
        for c in clicks { dropFood(atUV: c.0); var s: Float = 0; while s < Float(c.1) { step(dt: 1 / 30, time: t + s); s += 1 / 30 } }
        return try OffscreenRenderer.render(device: device, queue: queue, size: size, depth: true) { enc in self.encode(enc) }
    }

    public func renderFrame(size: CGSize, time: Double, dt: Double) throws -> CGImage {
        updateUniforms(size: size, time: Float(time))
        step(dt: Float(dt), time: Float(time))
        return try OffscreenRenderer.render(device: device, queue: queue, size: size, depth: true) { enc in self.encode(enc) }
    }

    private func encode(_ enc: MTLRenderCommandEncoder) {
        var uu = u
        enc.setDepthStencilState(depthOff)
        enc.setRenderPipelineState(bgPipeline)
        enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if !fish.isEmpty {
            let inst = fish.map { f in
                Instance(posScale: SIMD4(f.pos, f.scale),
                         dirPhase: SIMD4(simd_length(f.vel) > 1e-4 ? simd_normalize(f.vel) : SIMD3(1, 0, 0), f.phase),
                         color: SIMD4(f.color, f.pattern))
            }
            ring = (ring + 1) % 3
            let bytes = MemoryLayout<Instance>.stride * inst.count
            if instanceBuffers[ring].map({ $0.length < bytes }) ?? true {
                instanceBuffers[ring] = device.makeBuffer(length: max(bytes, 4096), options: .storageModeShared)
            }
            if let buf = instanceBuffers[ring] {
                inst.withUnsafeBytes { buf.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
                enc.setDepthStencilState(depthWrite)
                enc.setCullMode(.none)
                enc.setRenderPipelineState(fishPipeline)
                enc.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
                enc.setVertexBuffer(buf, offset: 0, index: 1)
                enc.setVertexBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 2)
                enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                          indexBuffer: indexBuffer, indexBufferOffset: 0, instanceCount: inst.count)
            }
        }

        var parts = bubbles.map { Particle(x: $0.x, y: $0.y, z: $0.z, kind: 0) }
        parts += food.map { Particle(x: $0.x, y: $0.y, z: $0.z, kind: 1) }
        if !parts.isEmpty {
            enc.setDepthStencilState(depthRead)
            enc.setRenderPipelineState(particlePipeline)
            parts.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }   // ≤ 72 × 16 B
            enc.setVertexBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: parts.count)
        }
    }
}

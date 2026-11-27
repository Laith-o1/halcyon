import Foundation
import simd

/// Deterministic, cheap koi behaviour. Pond coordinates: x in 0…aspect, y in 0…1 (top-left origin).
struct KoiSimulation {
    struct Koi {
        var pos: SIMD2<Float>
        var heading: Float
        var speed: Float
        var turn: Float = 0
        var phase: Float
        var wander: Float
        var kind: Float
        var seed: Float
        var len: Float
    }

    struct Pad {
        var pos: SIMD2<Float>
        var size: Float
        var angle: Float
        var seed: Float
        var drift: SIMD2<Float>
    }

    struct Ripple { var pos: SIMD2<Float>; var time: Float }

    struct Petal { var pos: SIMD2<Float>; var vel: SIMD2<Float>; var angle: Float; var spin: Float; var size: Float }

    struct Turtle { var pos: SIMD2<Float>; var heading: Float; var wander: Float; var phase: Float }

    private(set) var aspect: Float
    private(set) var koi: [Koi] = []
    private(set) var pads: [Pad] = []
    private(set) var ripple: Ripple?
    private(set) var petals: [Petal] = []
    private(set) var turtle: Turtle?
    var swimSpeed: Float = 1
    private var rng: SplitMix64

    /// How long fish stay interested in a ripple, then how long they scatter.
    static let gatherSeconds: Float = 5.5
    static let scatterSeconds: Float = 2.0

    init(aspect: Float, seed: UInt64) {
        self.aspect = aspect
        rng = SplitMix64(seed: seed)
    }

    mutating func setAspect(_ a: Float) {
        guard abs(a - aspect) > 0.001 else { return }
        let sx = a / aspect
        for i in koi.indices { koi[i].pos.x *= sx }
        for i in pads.indices { pads[i].pos.x *= sx }
        aspect = a
    }

    mutating func setKoiCount(_ n: Int) {
        let n = max(0, min(n, 24))
        while koi.count > n { koi.removeLast() }
        while koi.count < n {
            let i = koi.count
            koi.append(Koi(
                pos: SIMD2(rng.float(0.1, aspect - 0.1), rng.float(0.1, 0.9)),
                heading: rng.float(0, 2 * .pi),
                speed: 0.04,
                phase: rng.float(0, 6.28),
                wander: rng.float(0, 2 * .pi),
                kind: Float(i % 6),
                seed: rng.float(0, 1),
                len: rng.float(0.10, 0.135)))
        }
    }

    mutating func setPadCount(_ n: Int) {
        let n = max(0, min(n, 8))
        while pads.count > n { pads.removeLast() }
        while pads.count < n {
            // Pads sit near the edges so they don't hide the fish.
            let edge = rng.next() % 4
            let along = rng.float(0.08, 0.92)
            var p: SIMD2<Float>
            switch edge {
            case 0: p = SIMD2(along * aspect, rng.float(0.06, 0.16))
            case 1: p = SIMD2(along * aspect, rng.float(0.84, 0.94))
            case 2: p = SIMD2(rng.float(0.05, 0.14) * aspect, along)
            default: p = SIMD2(rng.float(0.86, 0.95) * aspect, along)
            }
            pads.append(Pad(pos: p, size: rng.float(0.07, 0.11), angle: rng.float(0, 6.28),
                            seed: rng.float(0, 1), drift: SIMD2(rng.float(-1, 1), rng.float(-1, 1)) * 0.002))
        }
    }

    mutating func ripple(at p: SIMD2<Float>, time: Float) { ripple = Ripple(pos: p, time: time) }

    mutating func setPetalCount(_ n: Int) {
        let n = max(0, min(n, 24))
        while petals.count > n { petals.removeLast() }
        while petals.count < n {
            petals.append(Petal(pos: SIMD2(rng.float(0, aspect), rng.float(0, 1)),
                                vel: SIMD2(rng.float(0.004, 0.012), rng.float(-0.004, 0.004)),
                                angle: rng.float(0, 6.28), spin: rng.float(-0.4, 0.4), size: rng.float(0.032, 0.046)))
        }
    }

    mutating func setTurtle(_ on: Bool) {
        if on, turtle == nil {
            turtle = Turtle(pos: SIMD2(rng.float(0.2, aspect - 0.2), rng.float(0.2, 0.8)), heading: rng.float(0, 6.28),
                            wander: rng.float(0, 6.28), phase: 0)
        } else if !on { turtle = nil }
    }

    mutating func step(dt: Float, time: Float) {
        guard dt > 0 else { return }
        let n = koi.count
        for i in 0..<n {
            var k = koi[i]
            var desired = SIMD2<Float>(cos(k.wander), sin(k.wander))
            var targetSpeed: Float = 0.035 + 0.015 * k.seed

            // Wander: slow random walk of the preferred direction.
            k.wander += (rng.float(-1, 1) * 1.6) * dt

            // Gather around the latest ripple, then scatter.
            if let r = ripple {
                let age = time - r.time
                let toR = r.pos - k.pos
                let dist = simd_length(toR)
                let reaction = k.seed * 0.6                     // staggered response
                if age > reaction && age < Self.gatherSeconds && dist < 0.9 {
                    let orbitR: Float = 0.07 + 0.05 * k.seed
                    let dirIn = toR / max(dist, 1e-4)
                    let tangent = SIMD2(-dirIn.y, dirIn.x) * (k.seed > 0.5 ? 1 : -1)
                    if dist > orbitR * 1.4 {
                        desired = dirIn * 2.5
                        targetSpeed = 0.17
                    } else {
                        desired = tangent * 1.5 + dirIn * (dist - orbitR) * 12
                        targetSpeed = 0.05
                    }
                } else if age >= Self.gatherSeconds && age < Self.gatherSeconds + Self.scatterSeconds && dist < 0.4 {
                    desired = -toR / max(dist, 1e-4) * 2
                    targetSpeed = 0.09
                } else if age >= Self.gatherSeconds + Self.scatterSeconds {
                    ripple = nil
                }
            }

            // Separation.
            for j in 0..<n where j != i {
                let d = k.pos - koi[j].pos
                let l = simd_length(d)
                if l < 0.07, l > 1e-4 { desired += d / l * (0.07 - l) * 30 }
            }

            // Stay inside the pond.
            let m: Float = 0.08
            if k.pos.x < m { desired.x += (m - k.pos.x) * 40 }
            if k.pos.x > aspect - m { desired.x -= (k.pos.x - (aspect - m)) * 40 }
            if k.pos.y < m { desired.y += (m - k.pos.y) * 40 }
            if k.pos.y > 1 - m { desired.y -= (k.pos.y - (1 - m)) * 40 }

            // Turn toward the desired direction with a limited turn rate.
            let target = atan2(desired.y, desired.x)
            var diff = target - k.heading
            diff = atan2(sin(diff), cos(diff))
            let turn = max(-2.2, min(2.2, diff * 2.4))
            k.turn += (turn - k.turn) * min(1, dt * 6)
            k.heading += k.turn * dt
            if k.wander.isFinite == false { k.wander = k.heading }
            // Keep the wander direction near the heading so idle fish glide smoothly.
            k.wander += atan2(sin(k.heading - k.wander), cos(k.heading - k.wander)) * dt * 0.3

            k.speed += (targetSpeed - k.speed) * min(1, dt * 2)
            let dir = SIMD2<Float>(cos(k.heading), sin(k.heading))
            k.pos += dir * k.speed * swimSpeed * dt
            k.pos.x = max(0.01, min(aspect - 0.01, k.pos.x))
            k.pos.y = max(0.01, min(0.99, k.pos.y))
            k.phase += dt * (3 + k.speed * swimSpeed * 60)
            koi[i] = k
        }

        // Petals drift with a gentle current; ripple fronts push them outward.
        for i in petals.indices {
            var p = petals[i]
            var v = p.vel
            if let r = ripple {
                let age = time - r.time
                if age >= 0 && age < 4 {
                    let d = p.pos - r.pos, l = simd_length(d)
                    let front: Float = 0.03 + age * 0.16
                    if l > 1e-4 && abs(l - front) < 0.05 { v += d / l * 0.06 * (1 - age / 4) }
                }
            }
            p.pos += v * dt
            p.angle += p.spin * dt
            if p.pos.x > aspect + 0.03 { p.pos.x = -0.03 }
            if p.pos.x < -0.03 { p.pos.x = aspect + 0.03 }
            if p.pos.y > 1.03 { p.pos.y = -0.03 }
            if p.pos.y < -0.03 { p.pos.y = 1.03 }
            petals[i] = p
        }

        // The turtle paddles slowly and ignores the koi drama.
        if var t = turtle {
            t.wander += rng.float(-1, 1) * 0.8 * dt
            var desired = SIMD2<Float>(cos(t.wander), sin(t.wander))
            let m: Float = 0.12
            if t.pos.x < m { desired.x += 3 }; if t.pos.x > aspect - m { desired.x -= 3 }
            if t.pos.y < m { desired.y += 3 }; if t.pos.y > 1 - m { desired.y -= 3 }
            var diff = atan2(desired.y, desired.x) - t.heading
            diff = atan2(sin(diff), cos(diff))
            t.heading += max(-0.5, min(0.5, diff)) * dt
            t.pos += SIMD2(cos(t.heading), sin(t.heading)) * 0.012 * swimSpeed * dt
            t.phase += dt * 2.2
            turtle = t
        }

        for i in pads.indices {
            pads[i].pos += pads[i].drift * dt
            pads[i].angle += pads[i].drift.x * dt * 3
            // Drift back from the edges gently.
            if pads[i].pos.x < 0.02 || pads[i].pos.x > aspect - 0.02 { pads[i].drift.x *= -1 }
            if pads[i].pos.y < 0.02 || pads[i].pos.y > 0.98 { pads[i].drift.y *= -1 }
        }
    }

    /// Draw list in back-to-front order: turtle + koi shadows, turtle, koi, pad shadows, pads, petals.
    func sprites() -> [Sprite] {
        var out: [Sprite] = []
        out.reserveCapacity(koi.count * 2 + pads.count * 2 + petals.count + 2)
        let shadowOffset = SIMD2<Float>(0.010, 0.018)
        if let t = turtle {
            let dir = SIMD2<Float>(cos(t.heading), sin(t.heading))
            out.append(Sprite(pos: t.pos + shadowOffset, dir: dir, len: 0.105, bend: 0, phase: t.phase, kind: 14, seed: 0))
            out.append(Sprite(pos: t.pos, dir: dir, len: 0.105, bend: 0, phase: t.phase, kind: 13, seed: 0))
        }
        for k in koi {
            let dir = SIMD2<Float>(cos(k.heading), sin(k.heading))
            // Curve the body into the turn; sign flips because y points down.
            let bend = -k.turn * 0.22
            out.append(Sprite(pos: k.pos + shadowOffset, dir: dir, len: k.len, bend: bend, phase: k.phase, kind: 8, seed: k.seed))
        }
        for k in koi {
            let dir = SIMD2<Float>(cos(k.heading), sin(k.heading))
            out.append(Sprite(pos: k.pos, dir: dir, len: k.len, bend: -k.turn * 0.22, phase: k.phase, kind: k.kind, seed: k.seed))
        }
        for p in pads {
            out.append(Sprite(pos: p.pos + shadowOffset * 0.6, dir: SIMD2(cos(p.angle), sin(p.angle)), len: p.size,
                              bend: 0, phase: 0, kind: 11, seed: p.seed))
        }
        for p in pads {
            out.append(Sprite(pos: p.pos, dir: SIMD2(cos(p.angle), sin(p.angle)), len: p.size,
                              bend: 0, phase: 0, kind: 10, seed: p.seed))
        }
        for p in petals {
            out.append(Sprite(pos: p.pos, dir: SIMD2(cos(p.angle), sin(p.angle)), len: p.size,
                              bend: 0, phase: 0, kind: 12, seed: 0))
        }
        return out
    }
}

/// Small deterministic RNG (SplitMix64) so tests and snapshots are reproducible.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func float(_ lo: Float, _ hi: Float) -> Float {
        lo + (hi - lo) * Float(next() >> 40) / Float(1 << 24)
    }
}

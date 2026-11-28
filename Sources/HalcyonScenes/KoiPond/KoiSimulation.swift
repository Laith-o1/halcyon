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

    /// A ring every fish swims around, evenly spaced. Started by a click (times out) or by music
    /// (`sustained`: lasts until the music stops, then `endTime` is set and the fish drift away).
    struct Ripple {
        var pos: SIMD2<Float>
        var time: Float
        var radius: Float
        var slots: [Float]           // base angle per fish index (koi..., then the pufferfish)
        var orbit: Float = 0         // how far the whole circle has rotated
        var sustained = false
        var endTime: Float? = nil
    }

    /// Music input for this step: loudness 0…1 and a beat pulse 0…1 (decaying after each beat).
    var audioLevel: Float = 0
    var beat: Float = 0

    struct Petal { var pos: SIMD2<Float>; var vel: SIMD2<Float>; var angle: Float; var spin: Float; var size: Float }

    struct Turtle { var pos: SIMD2<Float>; var heading: Float; var wander: Float; var phase: Float }

    private(set) var aspect: Float
    private(set) var koi: [Koi] = []
    private(set) var pads: [Pad] = []
    private(set) var ripple: Ripple?
    private(set) var petals: [Petal] = []
    private(set) var turtle: Turtle?
    /// Optional pufferfish: steered like a koi (it joins the circle too), drawn differently.
    private(set) var puffer: Koi?
    var swimSpeed: Float = 1
    private var rng: SplitMix64

    /// How long the ring (and the fish crown around it) holds, then how long they drift away.
    static let gatherSeconds: Float = 6.5
    static let scatterSeconds: Float = 3.0
    /// Fish line up this far outside the ring.
    static let ringGap: Float = 0.045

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
                len: rng.float(0.15, 0.185)))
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

    /// Start a gather: assign each fish a slot around the ring, keeping their current angular order
    /// (so nobody has to swim through the circle) and rotating the whole set to the least travel.
    mutating func ripple(at p: SIMD2<Float>, time: Float, radius: Float = 0.34, sustained: Bool = false) {
        let fish = koi + (puffer.map { [$0] } ?? [])
        let n = fish.count
        guard n > 0 else { ripple = nil; return }
        let angles = fish.map { atan2($0.pos.y - p.y, $0.pos.x - p.x) }
        let order = angles.indices.sorted { angles[$0] < angles[$1] }
        let step = 2 * Float.pi / Float(n)
        // Circular mean of (angle - k*step) gives the rotation with the least total turning.
        var sx: Float = 0, sy: Float = 0
        for (k, idx) in order.enumerated() { let a = angles[idx] - Float(k) * step; sx += cos(a); sy += sin(a) }
        let base = atan2(sy, sx)
        var slots = [Float](repeating: 0, count: n)
        for (k, idx) in order.enumerated() { slots[idx] = base + Float(k) * step }
        // Keep the current rotation and music state if the ring just moves.
        let keepSustained = sustained || (ripple?.sustained == true && ripple?.endTime == nil)
        ripple = Ripple(pos: p, time: time, radius: radius, slots: slots, orbit: 0, sustained: keepSustained)
    }

    /// Music stopped: let the circle dissolve.
    mutating func endSustained(at time: Float) {
        if ripple?.sustained == true, ripple?.endTime == nil { ripple?.endTime = time }
    }

    /// Seconds since the circle started dispersing, or nil while it is still active.
    func dispersing(_ r: Ripple, at time: Float) -> Float? {
        if let e = r.endTime { return time - e }
        if !r.sustained, time - r.time > Self.gatherSeconds { return time - r.time - Self.gatherSeconds }
        return nil
    }

    /// Where fish `i` should wait during a gather (kept inside the pond).
    func slotPosition(_ i: Int, _ r: Ripple) -> SIMD2<Float> {
        let a = r.slots[i] + r.orbit, d = r.radius + Self.ringGap
        let p = r.pos + SIMD2(cos(a), sin(a)) * d
        return SIMD2(max(0.05, min(aspect - 0.05, p.x)), max(0.05, min(0.95, p.y)))
    }

    mutating func setPuffer(_ on: Bool) {
        if on, puffer == nil {
            puffer = Koi(pos: SIMD2(rng.float(0.2, aspect - 0.2), rng.float(0.2, 0.8)), heading: rng.float(0, 6.28),
                         speed: 0.02, phase: 0, wander: rng.float(0, 6.28), kind: 15, seed: rng.float(0, 1), len: 0.07)
        } else if !on { puffer = nil }
        if ripple != nil, let r = ripple { ripple(at: r.pos, time: r.time, radius: r.radius) }   // re-slot
    }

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

    /// Time of the latest step (for drawing fades).
    private(set) var lastTime: Float = 0

    mutating func step(dt: Float, time: Float) {
        guard dt > 0 else { return }
        lastTime = time
        var fish = koi + (puffer.map { [$0] } ?? [])
        let n = fish.count
        var active = false
        if var r = ripple {
            if r.slots.count != n { ripple = nil }
            else if let d = dispersing(r, at: time), d >= Self.scatterSeconds { ripple = nil }
            else {
                // The circle turns continuously; music makes it turn faster.
                r.orbit += dt * (0.32 + audioLevel * 0.55 + beat * 0.25)
                ripple = r
                active = true
            }
        }
        for i in 0..<n {
            var k = fish[i]
            let isPuffer = k.kind > 14.5
            var desired = SIMD2<Float>(cos(k.wander), sin(k.wander))
            var targetSpeed: Float = (isPuffer ? 0.02 : 0.035) + 0.015 * k.seed
            let circling = active && dispersing(ripple!, at: time) == nil
            k.wander += (rng.float(-1, 1) * 1.6) * dt

            if let r = ripple, active {
                let toCenter = r.pos - k.pos
                if circling {
                    let age = time - r.time
                    if age >= k.seed * 0.35 {
                        // Chase a point slightly ahead of the fish's moving slot: they swim around the ring.
                        var ahead = r
                        ahead.orbit += 0.35
                        let target = slotPosition(i, ahead)
                        let to = target - k.pos
                        let dist = simd_length(to)
                        desired = to / max(dist, 1e-4)
                        let orbitSpeed = (0.32 + audioLevel * 0.55) * (r.radius + Self.ringGap)
                        targetSpeed = min(0.24, orbitSpeed + dist * 0.8)
                    }
                } else {
                    // Drift outward and go back to wandering.
                    let out = -toCenter / max(simd_length(toCenter), 1e-4)
                    desired = out * 1.5 + desired * 0.5
                    targetSpeed = 0.045
                    k.wander = atan2(out.y, out.x)
                }
            }
            // A beat gives every fish a little burst.
            targetSpeed *= 1 + beat * 0.6

            // Separation (light while lining up, so the crown stays even).
            let sepR: Float = circling ? 0.06 : 0.10
            for j in 0..<n where j != i {
                let d = k.pos - fish[j].pos
                let l = simd_length(d)
                if l < sepR, l > 1e-4 { desired += d / l * (sepR - l) * (circling ? 12 : 30) }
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
            let turn = max(-2.4, min(2.4, diff * 2.6))
            k.turn += (turn - k.turn) * min(1, dt * 6)
            k.heading += k.turn * dt
            if k.wander.isFinite == false { k.wander = k.heading }
            if !active {
                k.wander += atan2(sin(k.heading - k.wander), cos(k.heading - k.wander)) * dt * 0.3
            }

            k.speed += (targetSpeed - k.speed) * min(1, dt * 2.5)
            let dir = SIMD2<Float>(cos(k.heading), sin(k.heading))
            k.pos += dir * k.speed * swimSpeed * dt
            k.pos.x = max(0.01, min(aspect - 0.01, k.pos.x))
            k.pos.y = max(0.01, min(0.99, k.pos.y))
            k.phase += dt * (3 + k.speed * swimSpeed * 60 + beat * 8)
            fish[i] = k
        }
        if puffer != nil { puffer = fish.removeLast() }
        koi = fish

        // Petals drift with a gentle current; ripple fronts push them outward.
        for i in petals.indices {
            var p = petals[i]
            var v = p.vel
            if let r = ripple, time - r.time < 1.0 {
                // The ring appearing nudges nearby petals outward a little.
                let d = p.pos - r.pos, l = simd_length(d)
                if l > 1e-4 && l < r.radius + 0.05 { v += d / l * 0.03 }
            }
            p.pos += v * dt
            p.angle += p.spin * dt
            if p.pos.x > aspect + 0.03 { p.pos.x = -0.03 }
            if p.pos.x < -0.03 { p.pos.x = aspect + 0.03 }
            if p.pos.y > 1.03 { p.pos.y = -0.03 }
            if p.pos.y < -0.03 { p.pos.y = 1.03 }
            petals[i] = p
        }

        beat = max(0, beat - dt * 3)          // beat pulses fade quickly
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
        // The ring sits on the water, under every fish. It pulses with the beat.
        if let r = ripple {
            let fadeIn = min(1, (lastTime - r.time) / 0.4)
            let fade = dispersing(r, at: lastTime).map { max(0, 1 - $0 / 1.2) } ?? 1
            let radius = r.radius * (1 + beat * 0.05)
            out.append(Sprite(pos: r.pos, dir: SIMD2(1, 0), len: radius * 2, bend: 0, phase: 0, kind: 17, seed: 0,
                              alpha: max(0, fadeIn) * fade))
        }
        if let t = turtle {
            let dir = SIMD2<Float>(cos(t.heading), sin(t.heading))
            out.append(Sprite(pos: t.pos + shadowOffset, dir: dir, len: 0.105, bend: 0, phase: t.phase, kind: 14, seed: 0))
            out.append(Sprite(pos: t.pos, dir: dir, len: 0.105, bend: 0, phase: t.phase, kind: 13, seed: 0))
        }
        if let p = puffer {
            let dir = SIMD2<Float>(cos(p.heading), sin(p.heading))
            out.append(Sprite(pos: p.pos + shadowOffset * 0.8, dir: dir, len: p.len, bend: 0, phase: p.phase, kind: 16, seed: p.seed))
            out.append(Sprite(pos: p.pos, dir: dir, len: p.len, bend: 0, phase: p.phase, kind: 15, seed: p.seed))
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

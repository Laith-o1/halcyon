import XCTest
import simd
@testable import HalcyonCore
@testable import HalcyonScenes

final class KoiSimulationTests: XCTestCase {
    private func meanDistance(_ sim: KoiSimulation, to p: SIMD2<Float>) -> Float {
        sim.koi.map { simd_length($0.pos - p) }.reduce(0, +) / Float(sim.koi.count)
    }

    func testPetalsAndTurtleStayAround() {
        var sim = KoiSimulation(aspect: 1.6, seed: 5)
        sim.setPetalCount(10); sim.setTurtle(true)
        var t: Float = 0
        for _ in 0..<(30 * 120) { sim.step(dt: 1.0 / 30, time: t); t += 1.0 / 30 }   // two minutes
        for p in sim.petals { XCTAssert((-0.05...1.65).contains(p.pos.x) && (-0.05...1.05).contains(p.pos.y)) }
        let turtle = try! XCTUnwrap(sim.turtle)
        XCTAssert((0...1.6).contains(turtle.pos.x) && (0...1).contains(turtle.pos.y))
        sim.setTurtle(false); XCTAssertNil(sim.turtle)
    }

    func testKoiStayInsidePond() {
        var sim = KoiSimulation(aspect: 1.6, seed: 1)
        sim.setKoiCount(20)
        var t: Float = 0
        for _ in 0..<(60 * 60) { sim.step(dt: 1.0 / 60, time: t); t += 1.0 / 60 }   // one minute
        for k in sim.koi {
            XCTAssert((0...1.6).contains(k.pos.x) && (0...1).contains(k.pos.y), "koi left the pond: \(k.pos)")
            XCTAssert(k.pos.x.isFinite && k.heading.isFinite)
        }
    }

    private func run(_ sim: inout KoiSimulation, seconds: Float, from t: inout Float) {
        for _ in 0..<Int(seconds * 30) { sim.step(dt: 1.0 / 30, time: t); t += 1.0 / 30 }
    }

    func testKoiSwimAroundTheRingEvenlyThenDisperse() {
        var sim = KoiSimulation(aspect: 1.6, seed: 7)
        sim.setKoiCount(12)
        var t: Float = 0
        run(&sim, seconds: 4, from: &t)
        let c = SIMD2<Float>(0.8, 0.5), R: Float = 0.34
        sim.ripple(at: c, time: t, radius: R)
        run(&sim, seconds: 4.5, from: &t)

        // On the ring: most fish within a band around radius + gap.
        let target = R + KoiSimulation.ringGap
        let onRing = sim.koi.filter { abs(simd_length($0.pos - c) - target) < 0.07 }.count
        XCTAssertGreaterThanOrEqual(onRing, 10, "fish should line the ring")
        // Evenly spaced: largest angular gap not much bigger than the ideal 30°.
        let angles = sim.koi.map { atan2($0.pos.y - c.y, $0.pos.x - c.x) }.sorted()
        var gaps = zip(angles.dropFirst(), angles).map { $0 - $1 }
        gaps.append(angles.first! + 2 * .pi - angles.last!)
        XCTAssertLessThan(gaps.max()!, (2 * .pi / 12) * 2.2)
        // Still swimming: they keep moving around the ring.
        let before = sim.koi.map(\.pos)
        run(&sim, seconds: 1, from: &t)
        let moved = zip(before, sim.koi.map(\.pos)).filter { simd_length($0 - $1) > 0.05 }.count
        XCTAssertGreaterThanOrEqual(moved, 10, "fish keep swimming around")

        run(&sim, seconds: KoiSimulation.gatherSeconds + KoiSimulation.scatterSeconds, from: &t)
        XCTAssertNil(sim.ripple, "a click circle ends on its own")
    }

    func testMusicKeepsTheCircleUntilItStops() {
        var sim = KoiSimulation(aspect: 1.6, seed: 2)
        sim.setKoiCount(8); sim.setPuffer(true)
        var t: Float = 0
        sim.ripple(at: SIMD2(0.8, 0.5), time: t, radius: 0.34, sustained: true)
        XCTAssertEqual(sim.ripple?.slots.count, 9, "the pufferfish joins the circle")
        run(&sim, seconds: KoiSimulation.gatherSeconds * 2, from: &t)
        XCTAssertNotNil(sim.ripple, "music circles don't time out")
        sim.endSustained(at: t)
        run(&sim, seconds: KoiSimulation.scatterSeconds + 0.5, from: &t)
        XCTAssertNil(sim.ripple)
    }

    func testCountsClampedAndSpriteBudgetFitsSetVertexBytes() {
        var sim = KoiSimulation(aspect: 1.6, seed: 3)
        sim.setKoiCount(999); sim.setPadCount(999)
        XCTAssertEqual(sim.koi.count, 24); XCTAssertEqual(sim.pads.count, 8)
        XCTAssertLessThanOrEqual(sim.sprites().count * MemoryLayout<Sprite>.stride, 4096)
        sim.setPetalCount(999); sim.setTurtle(true)
        XCTAssertEqual(sim.petals.count, 24)
        XCTAssertGreaterThan(sim.sprites().count * MemoryLayout<Sprite>.stride, 4096, "big lists use the buffer ring")
        XCTAssertEqual(MemoryLayout<Sprite>.stride, 48)
    }
}

@MainActor
final class KoiPondRenderTests: XCTestCase {
    /// Music for ~1.5 s starts a sustained circle; silence for 3+ s dissolves it.
    func testMusicStartsAndStopsTheCircle() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let rt = try KoiPondRuntime(device: device, seed: 4)
        func feed(_ level: Float, for seconds: Double) {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { rt.setAudio(level: level, beat: false); RunLoop.current.run(until: Date().addingTimeInterval(1.0 / 30)) }
        }
        feed(0.4, for: 1.2)
        XCTAssertEqual(rt.debugCircle?.sustained, true, "music should start a circle")
        feed(0.0, for: 3.4)
        XCTAssertNotNil(rt.debugCircle?.endTime, "silence should end it")
    }

    func testRendersWaterAndKoi() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let runtime = try KoiPondRuntime(device: device, seed: 42)
        let image = try runtime.renderStill(size: CGSize(width: 480, height: 300), time: 10, clicks: [])
        XCTAssertEqual(image.width, 480)
        // Count pixels that are clearly not water (water is cyan-ish: blue > red).
        let data = image.dataProvider!.data! as Data
        var nonWater = 0, water = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let b = data[i], r = data[i + 2]          // BGRA
            if r > b { nonWater += 1 } else { water += 1 }
        }
        XCTAssertGreaterThan(water, nonWater * 5, "mostly water")
        XCTAssertGreaterThan(nonWater, 200, "koi / pads visible")
    }
}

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

    func testKoiGatherAroundRippleThenScatter() {
        var sim = KoiSimulation(aspect: 1.6, seed: 7)
        sim.setKoiCount(10)
        var t: Float = 0
        for _ in 0..<120 { sim.step(dt: 1.0 / 30, time: t); t += 1.0 / 30 }
        let p = SIMD2<Float>(0.8, 0.5)
        let before = meanDistance(sim, to: p)
        sim.ripple(at: p, time: t)
        for _ in 0..<(30 * 4) { sim.step(dt: 1.0 / 30, time: t); t += 1.0 / 30 }    // 4 s gathering
        let gathered = meanDistance(sim, to: p)
        XCTAssertLessThan(gathered, before * 0.6, "koi should swim toward the ripple")
        XCTAssertLessThan(gathered, 0.16)
        for _ in 0..<(30 * 4) { sim.step(dt: 1.0 / 30, time: t); t += 1.0 / 30 }    // scatter + idle
        XCTAssertNil(sim.ripple, "ripple interest should expire")
        XCTAssertGreaterThan(meanDistance(sim, to: p), gathered)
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

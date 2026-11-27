import XCTest
@testable import HalcyonCore
@testable import HalcyonScenes

@MainActor
final class AquariumTests: XCTestCase {
    func testLayoutsMatchShaders() {
        XCTAssertEqual(MemoryLayout<AquariumRuntime.Vertex>.stride, 28)
        XCTAssertEqual(MemoryLayout<AquariumRuntime.Instance>.stride, 48)
        XCTAssertEqual(MemoryLayout<AquariumRuntime.Particle>.stride, 16)
        XCTAssertEqual(MemoryLayout<AquariumRuntime.Uniforms>.stride, 160)
    }

    func testMeshIsValid() {
        let (v, idx) = AquariumRuntime.makeFishMesh()
        XCTAssertGreaterThan(v.count, 100)
        XCTAssertEqual(idx.count % 3, 0)
        XCTAssertTrue(idx.allSatisfy { Int($0) < v.count })
    }

    func testFishEatFoodAndStayInTank() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let aq = try AquariumRuntime(device: device, seed: 3)
        _ = try aq.renderStill(size: CGSize(width: 320, height: 200), time: 1, clicks: [])   // sets up the camera
        aq.dropFood(atUV: SIMD2(0.5, 0.4))
        XCTAssertEqual(aq.food.count, 6)
        var t: Float = 0
        for _ in 0..<(30 * 20) { aq.step(dt: 1 / 30, time: t); t += 1 / 30 }
        XCTAssertLessThan(aq.food.count, 6, "fish should eat some pellets within 20 s")
        let b = AquariumRuntime.bounds
        for f in aq.fish {
            XCTAssert(all(f.pos .>= b.min) && all(f.pos .<= b.max), "fish left the tank: \(f.pos)")
        }
    }

    func testRendersSomething() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let aq = try AquariumRuntime(device: device, seed: 9)
        let img = try aq.renderStill(size: CGSize(width: 400, height: 250), time: 5, clicks: [])
        let d = img.dataProvider!.data! as Data
        var blue = 0
        for i in stride(from: 0, to: d.count, by: 4) where d[i] > d[i + 2] { blue += 1 }   // BGRA: water is blue
        XCTAssertGreaterThan(blue, d.count / 4 / 4)
    }
}

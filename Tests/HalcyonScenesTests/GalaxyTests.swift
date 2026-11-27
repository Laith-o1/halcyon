import XCTest
@testable import HalcyonCore
@testable import HalcyonScenes

@MainActor
final class GalaxyTests: XCTestCase {
    func testStarLayoutMatchesShader() {
        XCTAssertEqual(MemoryLayout<GalaxyRuntime.Star>.stride, 32)   // packed_float3 layout in MSL
    }

    func testRendersStarsAndClickBrightens() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal") }
        let g = try GalaxyRuntime(device: device)
        func brightness(_ img: CGImage) -> Double {
            let d = img.dataProvider!.data! as Data
            var sum = 0.0
            for i in stride(from: 0, to: d.count, by: 4) { sum += Double(d[i]) + Double(d[i + 1]) + Double(d[i + 2]) }
            return sum / Double(d.count)
        }
        let calm = brightness(try g.renderStill(size: CGSize(width: 400, height: 250), time: 10, clicks: []))
        let shock = brightness(try g.renderStill(size: CGSize(width: 400, height: 250), time: 10, clicks: [(SIMD2(0.55, 0.6), 1.0)]))
        XCTAssertGreaterThan(calm, 5, "stars visible")
        XCTAssertGreaterThan(shock, calm, "shockwave brightens stars")
    }
}

import XCTest
@testable import HalcyonCore

final class BeatDetectorTests: XCTestCase {
    /// 120 BPM kick pattern on top of quiet music: beats every 0.5 s should be detected.
    func testDetectsRegularBeatsAndAdaptiveLevel() {
        var d = BeatDetector()
        let dt: Float = 512.0 / 48000
        var beats = 0, t: Float = 0
        while t < 6 {
            let phase = t.truncatingRemainder(dividingBy: 0.5)
            let rms: Float = phase < 0.05 ? 0.30 : 0.05
            if d.process(rms: rms, dt: dt), t > 1 { beats += 1 }
            t += dt
        }
        XCTAssertTrue((9...11).contains(beats), "expected ~10 beats in 5 s, got \(beats)")
        XCTAssertGreaterThan(d.level, 0.1)
    }

    func testSilenceHasNoBeatsAndZeroLevel() {
        var d = BeatDetector()
        var beats = 0
        for _ in 0..<500 { if d.process(rms: 0.0005, dt: 0.01) { beats += 1 } }
        XCTAssertEqual(beats, 0)
        XCTAssertLessThan(d.level, 0.01)
    }

    func testSteadyToneIsLoudButNotBeating() {
        var d = BeatDetector()
        var beats = 0
        for i in 0..<600 { if d.process(rms: 0.2, dt: 0.01), i > 100 { beats += 1 } }
        XCTAssertEqual(beats, 0, "no beats in a constant tone")
        XCTAssertGreaterThan(d.level, 0.8)
    }
}

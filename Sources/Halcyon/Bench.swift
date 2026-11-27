import AppKit
import HalcyonCore

/// `--bench <seconds>`: render the current wallpaper as if visible, then print CPU usage and exit.
/// Pair with a GPU sampler (scripts/bench.sh) for the full picture.
@MainActor
enum Bench {
    static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }

    static func run(engine: WallpaperEngine, seconds: Double) {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Let startup settle, then measure.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in
            MainActor.assumeIsolated {
                engine.forceVisible = true
                let c0 = cpuSeconds(), t0 = Date()
                Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        let cpu = cpuSeconds() - c0, wall = Date().timeIntervalSince(t0)
                        let fps = engine.appliedFps.values.max() ?? 0
                        print(String(format: "bench %@: %d fps target, CPU %.2f%% of one core over %.0fs",
                                     engine.currentPack?.id ?? "?", fps, cpu / wall * 100, wall))
                        exit(0)
                    }
                }
            }
        }
    }
}

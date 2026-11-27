import Foundation

/// What the wallpaper should do while the Mac runs on battery or Low Power Mode.
public enum BatteryMode: String, Codable, Sendable, CaseIterable {
    /// Stop rendering; the last frame stays on screen.
    case pause
    /// Keep animating at a reduced frame rate.
    case reduced
    /// Ignore battery state (not recommended).
    case full
}

public enum ThermalLevel: Int, Sendable, Comparable {
    case nominal, fair, serious, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Everything the governor looks at to decide a frame rate. Pure value: easy to test.
public struct PowerState: Sendable, Equatable {
    public var wallpaperVisible = true      // window occlusion: false when covered / fullscreen app / other Space
    public var screenLocked = false
    public var displayAsleep = false
    public var userPaused = false
    public var onBattery = false
    public var lowPowerMode = false
    public var thermal: ThermalLevel = .nominal
    /// Seconds since the last click/hover the wallpaper reacted to (nil = none yet).
    public var secondsSinceInteraction: Double? = nil

    public init() {}
}

public struct PowerPolicy: Sendable, Equatable {
    public var batteryMode: BatteryMode = .pause
    public var reducedFps = 15
    public var interactionBoostFps = 60
    public var interactionBoostSeconds = 2.0

    public init() {}

    /// Target frames per second. 0 means fully paused (no GPU work at all).
    public func targetFps(for s: PowerState, manifestDefault: Int) -> Int {
        if s.userPaused || s.screenLocked || s.displayAsleep || !s.wallpaperVisible { return 0 }
        if s.thermal >= .critical { return 0 }

        var fps = manifestDefault
        if let t = s.secondsSinceInteraction, t <= interactionBoostSeconds {
            fps = max(fps, interactionBoostFps)
        }
        if s.onBattery || s.lowPowerMode {
            switch batteryMode {
            case .pause: return 0
            case .reduced: fps = min(fps, reducedFps)
            case .full: break
            }
        }
        if s.thermal >= .serious { fps = min(fps, reducedFps) }
        return max(0, min(fps, 120))
    }
}

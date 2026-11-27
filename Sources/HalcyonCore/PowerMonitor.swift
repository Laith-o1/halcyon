import AppKit
import IOKit.ps

/// Watches system power signals and reports a fresh `PowerState` (minus per-window visibility,
/// which the engine adds) whenever anything changes. Event-driven: no polling.
@MainActor
public final class PowerMonitor {
    public private(set) var state = PowerState()
    public var onChange: (@MainActor (PowerState) -> Void)?

    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var psSource: CFRunLoopSource?

    public init() {}

    public func start() {
        refreshPowerSource()
        state.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        state.thermal = Self.thermal()

        let nc = NotificationCenter.default
        let ws = NSWorkspace.shared.notificationCenter
        let dnc = DistributedNotificationCenter.default()

        observe(nc, .NSProcessInfoPowerStateDidChange) { $0.state.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        observe(nc, ProcessInfo.thermalStateDidChangeNotification) { $0.state.thermal = Self.thermal() }
        observe(ws, NSWorkspace.screensDidSleepNotification) { $0.state.displayAsleep = true }
        observe(ws, NSWorkspace.screensDidWakeNotification) { $0.state.displayAsleep = false }
        observe(ws, NSWorkspace.willSleepNotification) { $0.state.displayAsleep = true }
        observe(ws, NSWorkspace.didWakeNotification) { $0.state.displayAsleep = false }
        observe(dnc, Notification.Name("com.apple.screenIsLocked")) { $0.state.screenLocked = true }
        observe(dnc, Notification.Name("com.apple.screenIsUnlocked")) { $0.state.screenLocked = false }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.refreshPowerSource(); me.emit() }
        }, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            psSource = src
        }
    }

    public func stop() {
        tokens.forEach { $0.0.removeObserver($0.1) }
        tokens.removeAll()
        if let psSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), psSource, .defaultMode) }
        psSource = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ update: @escaping @MainActor (PowerMonitor) -> Void) {
        let t = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                update(self); self.emit()
            }
        }
        tokens.append((center, t))
    }

    private func emit() { onChange?(state) }

    private func refreshPowerSource() {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let type = info.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        state.onBattery = (type == kIOPSBatteryPowerValue)
    }

    private static func thermal() -> ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .serious
        }
    }
}

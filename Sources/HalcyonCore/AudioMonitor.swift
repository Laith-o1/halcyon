import AudioToolbox
import CoreAudio
import Foundation

/// Turns audio energy into a 0…1 loudness and beat events. Pure and deterministic (tested).
/// Loudness adapts to the current volume (so quiet and loud listening both "dance");
/// beats are energy spikes well above the recent average, at most ~4 per second.
public struct BeatDetector: Sendable {
    private var avg: Float = 0            // ~1 s average energy
    private var peak: Float = 1e-4        // slowly decaying peak, for normalising loudness
    private var sinceBeat: Float = 1
    public private(set) var level: Float = 0

    public init() {}

    /// Feed the RMS of the latest block (`dt` seconds long). Returns true on a beat.
    public mutating func process(rms: Float, dt: Float) -> Bool {
        let e = rms * rms
        avg += (e - avg) * min(1, dt / 1.0)
        peak = max(rms, peak * (1 - min(1, dt * 0.15)))
        let silent = rms < 0.002                            // ≈ -54 dBFS: treat as silence
        let target = silent ? 0 : min(1, rms / max(peak, 1e-4))
        level += (target - level) * min(1, dt * 8)
        sinceBeat += dt
        if !silent, sinceBeat > 0.25, e > avg * 1.6, e > 1e-5 {
            sinceBeat = 0
            return true
        }
        return false
    }
}

/// Listens to the Mac's system audio output (what you hear: Spotify, Music, YouTube…) through a
/// Core Audio process tap (macOS 14.2+). Only loudness and beats leave this class; audio is never
/// recorded or stored. Needs the one-time "System Audio Recording" permission.
/// Callbacks arrive on the main queue at most ~30 times per second.
public final class AudioMonitor: @unchecked Sendable {
    public var onUpdate: (@MainActor (Float, Bool) -> Void)?
    public private(set) var isRunning = false
    public private(set) var lastError: String?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "halcyon.audio", qos: .userInitiated)
    private var detector = BeatDetector()
    private var pendingBeat = false
    private var lastDelivery: Double = 0
    private var sampleRate: Double = 48000

    public init() {}

    public static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    public func start() {
        guard !isRunning else { return }
        guard #available(macOS 14.2, *) else { lastError = "needs macOS 14.2"; return }
        do { try startTap(); isRunning = true; lastError = nil }
        catch { lastError = "\(error)"; stop() }
    }

    public func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if #available(macOS 14.2, *), tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        isRunning = false
    }

    deinit { stop() }

    struct TapError: Error, CustomStringConvertible {
        let step: String; let status: OSStatus
        var description: String { "\(step) failed (\(status))" }
    }

    @available(macOS 14.2, *)
    private func startTap() throws {
        // 1. A private, unmuted tap on everything the Mac plays.
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        desc.name = "Halcyon music reaction"
        var tap = AudioObjectID(kAudioObjectUnknown)
        var st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr else { throw TapError(step: "create tap", status: st) }
        tapID = tap

        // 2. A private aggregate device that exposes the tap as an input.
        let agg: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Halcyon Tap",
            kAudioAggregateDeviceUIDKey: "app.halcyon.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        var aggID = AudioObjectID(kAudioObjectUnknown)
        st = AudioHardwareCreateAggregateDevice(agg as CFDictionary, &aggID)
        guard st == noErr else { throw TapError(step: "create aggregate device", status: st) }
        aggregateID = aggID

        // 3. Sample rate of the tap (for block durations).
        var fmt = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &fmt) == noErr, fmt.mSampleRate > 0 {
            sampleRate = fmt.mSampleRate
        }

        // 4. IO block: compute RMS of the float samples, run the detector, hand results to main.
        var proc: AudioDeviceIOProcID?
        st = AudioDeviceCreateIOProcIDWithBlock(&proc, aggID, queue) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard st == noErr, let proc else { throw TapError(step: "create IO proc", status: st) }
        procID = proc
        st = AudioDeviceStart(aggID, proc)
        guard st == noErr else { throw TapError(step: "start device", status: st) }
    }

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        var sum: Float = 0
        var count = 0
        for buf in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
            guard let data = buf.mData else { continue }
            let n = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let samples = data.assumingMemoryBound(to: Float.self)
            for i in 0..<n { sum += samples[i] * samples[i] }
            count += n
        }
        guard count > 0 else { return }
        let rms = (sum / Float(count)).squareRoot()
        let frames = Float(count) / 2                       // stereo
        if detector.process(rms: rms, dt: frames / Float(sampleRate)) { pendingBeat = true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDelivery >= 1.0 / 30.0 else { return }
        lastDelivery = now
        let level = detector.level, beat = pendingBeat
        pendingBeat = false
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onUpdate?(level, beat) }
        }
    }
}

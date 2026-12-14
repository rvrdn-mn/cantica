import AudioToolbox
import CoreAudio
import Foundation

/// Listens to everything the Mac is playing using a Core Audio process tap
/// (macOS 14.2+). Needs the "System Audio Recording Only" permission, which is
/// lighter than screen recording. macOS shows a purple audio-recording
/// indicator while it runs, which is why it only runs while music plays.
final class AudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "cantica.audio", qos: .utility) // efficiency cores are plenty
    /// Creating and removing the tap talks to the audio server, which can take many
    /// seconds while it's busy (say, as Music starts a song). That never happens on
    /// the main thread: it would freeze the whole app. Control-queue only: `active`.
    private let control = DispatchQueue(label: "cantica.audio.control", qos: .userInitiated)
    private var active = false
    /// Main thread: started, or starting.
    private(set) var isRunning = false
    private var pendingStop: DispatchWorkItem?
    let analyzer = Analyzer()

    enum TapError: LocalizedError {
        case unsupported, status(String, OSStatus)
        var errorDescription: String? {
            switch self {
            case .unsupported: return "Needs macOS 14.2 or newer."
            case let .status(what, s): return "\(what) failed (\(s))."
            }
        }
    }

    /// Main thread. Starts listening in the background; `done` gets the outcome on the main thread.
    func start(_ done: @escaping (Error?) -> Void = { _ in }) {
        pendingStop?.cancel(); pendingStop = nil
        guard !isRunning else { done(nil); return }
        isRunning = true
        control.async { [self] in
            do {
                try startNow()
                DispatchQueue.main.async { done(nil) }
            } catch {
                DispatchQueue.main.async { self.isRunning = false; done(error) }
            }
        }
    }

    /// Main thread. Stops listening, after `delay` seconds unless started again
    /// meanwhile, so the short pause between two songs doesn't rebuild the tap
    /// (each rebuild makes the audio server reconfigure the output).
    func stop(after delay: Double = 0) {
        guard isRunning else { return }
        if delay > 0 {
            guard pendingStop == nil else { return }
            let w = DispatchWorkItem { [weak self] in self?.pendingStop = nil; self?.stop() }
            pendingStop = w
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
            return
        }
        pendingStop?.cancel(); pendingStop = nil
        isRunning = false
        control.async { [self] in stopNow() }
    }

    /// Main thread: a pending delayed stop is called off (music started again).
    func keep() { pendingStop?.cancel(); pendingStop = nil }

    /// On quit: stop now and wait for it, so no listening device is left behind.
    func stopAndWait() {
        pendingStop?.cancel(); pendingStop = nil
        isRunning = false
        control.sync { stopNow() }
    }

    private func startNow() throws {
        guard !active else { return }
        guard #available(macOS 14.2, *) else { throw TapError.unsupported }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.name = "Cantica"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { throw TapError.status("Creating the audio tap", err) }
        tapID = tap

        // Sample rate of the tap, for the analyser's frequency bands.
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd) == noErr, asbd.mSampleRate > 0 {
            analyzer.sampleRate = Float(asbd.mSampleRate)
        }

        let outputUID = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Cantica Tap",
            kAudioAggregateDeviceUIDKey: "com.rvrdn.cantica.tap.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg)
        guard err == noErr else { stopNow(); throw TapError.status("Creating the listening device", err) }
        aggregateID = agg

        // Bigger buffers mean fewer wake-ups. Other apps keep their own latency.
        var frames: UInt32 = 1024
        var bufAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        _ = AudioObjectSetPropertyData(aggregateID, &bufAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)

        let analyzer = self.analyzer
        analyzer.reset()
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
            analyzer.process(input)
        }
        guard err == noErr else { stopNow(); throw TapError.status("Opening the audio stream", err) }
        err = AudioDeviceStart(aggregateID, procID)
        guard err == noErr else { stopNow(); throw TapError.status("Starting the audio stream", err) }
        active = true
    }

    private func stopNow() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown, #available(macOS 14.2, *) {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        active = false
    }

    /// Main thread. Restart when the user switches output (e.g. to AirPods).
    func restart() {
        guard isRunning else { return }
        pendingStop?.cancel(); pendingStop = nil
        control.async { [self] in
            stopNow()
            try? startNow()
        }
    }

    static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
        guard err == noErr else { throw TapError.status("Finding the output device", err) }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        err = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid)
        guard err == noErr, let uid else { throw TapError.status("Reading the output device", err) }
        return uid.takeRetainedValue() as String
    }

    /// Calls `handler` on the main queue whenever the default output device changes.
    static func observeOutputChanges(_ handler: @escaping () -> Void) {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { _, _ in
            handler()
        }
    }
}

import CoreAudio
import Foundation

/// Knows when the microphone is in use by any app (a call, a voice note),
/// from Core Audio's "running somewhere" flag on the default input. Event
/// driven: no polling. The app itself never uses the microphone.
final class CallMonitor {
    static let shared = CallMonitor()
    private(set) var micInUse = false
    var onChange: (Bool) -> Void = { _ in }
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.watchDefaultInput()
        }
        watchDefaultInput()
    }

    private lazy var runningListener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.check() }

    private func watchDefaultInput() {
        var running = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        if device != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(device, &running, .main, runningListener)
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return }
        device = id
        AudioObjectAddPropertyListenerBlock(device, &running, .main, runningListener)
        check()
    }

    private func check() {
        var on: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &on) == noErr else { return }
        let v = on != 0
        guard v != micInUse else { return }
        micInUse = v
        Diag.log("microphone \(v ? "in use" : "free")")
        onChange(v)
    }
}

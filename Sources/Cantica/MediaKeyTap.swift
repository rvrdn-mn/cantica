import AppKit

/// The keyboard's Next key (F9, or a media key) while songs wait in the notch's
/// queue: the key is taken here, so the queued song plays instead of the app's
/// own next track. Every other key, and Next with an empty queue, passes straight
/// through; the tap is switched off entirely while the queue is empty.
/// Needs Accessibility: without it nothing is installed and keys work as before.
/// (AirPods, Control Center and Siri don't come through here; see QueueHandoff.isUserSkip.)
final class MediaKeyTap {
    static let shared = MediaKeyTap()
    /// Marks the keys this app posts itself (MediaKey.press): they always pass.
    static let ownMark: Int64 = 0x4D52_4B59
    /// Called on the main thread for each Next press taken.
    var onNext: (() -> Void)?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var active = false
    var isInstalled: Bool { port != nil }

    /// On while the queue has songs. Tries to install the tap the first time it's
    /// needed (and again later, if Accessibility was granted meanwhile).
    func setActive(_ on: Bool) {
        active = on
        if on, port == nil { install() }
        if let port { CGEvent.tapEnable(tap: port, enable: on) }
    }

    private func install() {
        guard AXIsProcessTrusted() else { return } // never prompts from here
        let mask = CGEventMask(1) << 14 // NX_SYSDEFINED: media keys
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: mediaKeyTapCallback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Diag.log("media keys: tap unavailable")
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, p, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        port = p
        source = src
        Diag.log("media keys: Next plays the notch's queue")
    }

    /// Runs for every media key while active: kept trivial, no scripts here.
    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if active, let port { CGEvent.tapEnable(tap: port, enable: true) }
            return pass
        }
        guard active, type.rawValue == 14, event.getIntegerValueField(.eventSourceUserData) != Self.ownMark,
              let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        guard key == 17 || key == 19 else { return pass } // NX_KEYTYPE_NEXT, NX_KEYTYPE_FAST
        let down = (ns.data1 & 0xFF00) >> 8 == 0xA, isRepeat = ns.data1 & 1 == 1
        if down && !isRepeat { DispatchQueue.main.async { [weak self] in self?.onNext?() } }
        return nil // taken: the player never sees it (key up and repeats too)
    }
}

private func mediaKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

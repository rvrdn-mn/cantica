import AppKit
import Darwin

/// A borderless, click-through window that floats just above app windows but
/// below menus, on every Space and over full-screen apps.
func makeOverlayWindow(frame: CGRect, lockScreen: Bool) -> (NSWindow, CALayer) {
    let win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    win.isOpaque = false
    win.backgroundColor = .clear
    win.hasShadow = false
    win.ignoresMouseEvents = true
    win.level = .statusBar // menus and Spotlight still draw over it
    win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    win.isReleasedWhenClosed = false
    win.animationBehavior = .none

    let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    win.contentView = view
    win.orderFrontRegardless()
    if lockScreen { LockScreen.adopt(win) }
    return (win, view.layer!)
}

/// macOS has no public way to draw on the lock screen. Notch utilities do it
/// by moving their window into a SkyLight space that sits above the lock
/// screen. SkyLight is private, so everything here is looked up at runtime and
/// the feature quietly switches off if the symbols are not there.
enum LockScreen {
    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SpaceCreate = @convention(c) (Int32, Int32, Int32) -> UInt64
    private typealias SpaceSetLevel = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32

    private struct API {
        let connection: Int32
        let create: SpaceCreate
        let setLevel: SpaceSetLevel
        let show: ShowSpaces
        let add: AddWindows
    }

    private static let api: API? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY) else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            dlsym(h, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let main = sym("SLSMainConnectionID", MainConnection.self),
              let create = sym("SLSSpaceCreate", SpaceCreate.self),
              let setLevel = sym("SLSSpaceSetAbsoluteLevel", SpaceSetLevel.self),
              let show = sym("SLSShowSpaces", ShowSpaces.self),
              let add = sym("SLSSpaceAddWindowsAndRemoveFromSpaces", AddWindows.self) else { return nil }
        return API(connection: main(), create: create, setLevel: setLevel, show: show, add: add)
    }()

    /// The space above the lock screen. Made again if the system dropped it.
    private static var space: UInt64 = 0

    private static func ensureSpace(_ api: API, fresh: Bool) -> UInt64 {
        if space == 0 || fresh {
            space = api.create(api.connection, 1, 0)
        }
        guard space != 0 else { return 0 }
        // Raise and show it every time: after the display sleeps, the lock
        // screen comes back without it, which hid the scene (back to the wallpaper).
        _ = api.setLevel(api.connection, space, 400)
        _ = api.show(api.connection, [NSNumber(value: space)] as CFArray)
        return space
    }

    static var isAvailable: Bool { api != nil }

    static func adopt(_ window: NSWindow) {
        guard let api else { return }
        window.canBecomeVisibleWithoutLogin = true
        let sp = ensureSpace(api, fresh: false)
        guard sp != 0 else { Diag.log("lock screen: no space for the scene"); return }
        _ = api.add(api.connection, sp, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}

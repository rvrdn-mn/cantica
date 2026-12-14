import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Each word of the line is a star; sung words light up and are joined by a
/// thread of light to the word before.
struct ConstellationView: View {
    let line: LyricLine?
    let lit: Int
    let accent: Color
    var height: CGFloat = 34

    var body: some View {
        Canvas { ctx, size in
            guard let line, !line.words.isEmpty else { return }
            let n = line.words.count
            var rng = SeededRandom(seed: SeededRandom.hash(line.text))
            let usable = min(size.width - 24, CGFloat(n) * 34)
            var pts: [CGPoint] = []
            var prevY = 5 + rng.next() * (size.height - 10)
            for i in 0..<n {
                let x = n == 1 ? size.width / 2 : (size.width - usable) / 2 + usable * CGFloat(i) / CGFloat(n - 1) + (rng.next() - 0.5) * 8
                var y = prevY > size.height / 2 ? prevY - 6 - rng.next() * 9 : prevY + 6 + rng.next() * 9
                y = min(size.height - 5, max(5, y))
                prevY = y
                pts.append(CGPoint(x: x, y: y))
            }
            if lit >= 1 {
                var p = Path()
                p.move(to: pts[0])
                for i in 1...min(lit, n - 1) { p.addLine(to: pts[i]) }
                ctx.stroke(p, with: .color(accent.opacity(0.55)), lineWidth: 0.8)
            }
            for (i, pt) in pts.enumerated() {
                let on = i <= lit
                let r: CGFloat = i == lit ? 3 : (on ? 2.1 : 1.7)
                if on {
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - r * 3, y: pt.y - r * 3, width: r * 6, height: r * 6)),
                             with: .color(accent.opacity(i == lit ? 0.35 : 0.18)))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                         with: .color(Color.white.opacity(on ? 1 : 0.25)))
            }
        }
        .frame(height: height)
    }
}

struct LyricText: View {
    let line: LyricLine?
    let lit: Int
    let accent: Color
    var size: CGFloat = 15

    var body: some View {
        if let line {
            line.words.enumerated().reduce(Text("")) { acc, item in
                let (i, w) = item
                let color = i < lit ? Color.white.opacity(0.92) : (i == lit ? accent : Color.white.opacity(0.38))
                return acc + Text((i > 0 ? " " : "") + w.text).foregroundColor(color)
            }
            .font(.system(size: size, weight: .semibold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
        }
    }
}

/// The lock screen: a calm, centred cover with its own glow, the song, and the
/// lyric being sung as a constellation.
struct LockCardView: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(spacing: 18) {
            GlowingArt(image: model.artwork, size: 190, corner: 30, tint: model.accent)
                .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
            VStack(spacing: 4) {
                Text(model.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(model.artist).font(.system(size: 15)).foregroundStyle(Color.white.opacity(0.65)).lineLimit(1)
            }
            VStack(spacing: 6) {
                ConstellationView(line: model.currentLine, lit: model.lit, accent: model.accent, height: 36)
                LyricText(line: model.currentLine, lit: model.lit, accent: model.accent, size: 16)
                    .frame(minHeight: 22)
            }
            .opacity(model.currentLine == nil ? 0 : 1)
            .animation(.easeOut(duration: 0.3), value: model.lineIndex)
        }
        .shadow(color: .black.opacity(0.45), radius: 8, y: 2) // readable on any wallpaper
        .padding(30)
        .frame(width: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
    }
}

/// Shows the lock-screen scene or the simple card while locked and playing.
final class LockCard {
    let model = PanelModel()
    private var window: NSWindow?
    private let scene = LockSceneWindow()
    private let fullScreen = LockSceneWindow()

    /// The whole lock screen becomes the album and its stars ("Simple card" is gone).
    func show(on screen: NSScreen, style: LockStyle, lockScreen: Bool = true) {
        switch style {
        case .off: hide()
        case .scene, .card:
            window?.close(); window = nil
            scene.show(model: model, on: screen, lockScreen: lockScreen)
        }
    }

    func showFullScreen(on screen: NSScreen, onClose: @escaping () -> Void) {
        fullScreen.show(model: model, on: screen, lockScreen: false, onClose: onClose)
    }

    func hideFullScreen() { fullScreen.hide() }
    /// The lock card or the full-screen scene is on screen (the stress test checks this).
    var isShowing: Bool { window != nil || scene.isShowing || fullScreen.isShowing }
    var fullScreenShowing: Bool { fullScreen.isShowing }

    private func showCard(on screen: NSScreen, lockScreen: Bool) {
        guard window == nil else { return }
        let size = CGSize(width: 520, height: 460)
        let f = screen.frame
        // Centred, a little below the middle: clear of the clock above and the password below.
        let frame = CGRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2 - f.height * 0.03,
                           width: size.width, height: size.height)
        let win = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        win.isReleasedWhenClosed = false
        win.animationBehavior = .none
        let host = NSHostingView(rootView: LockCardView(model: model))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: size)
        win.contentView = host
        win.alphaValue = 0
        win.orderFrontRegardless()
        if lockScreen { LockScreen.adopt(win) }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.5
            win.animator().alphaValue = 1
        }
        window = win
    }

    func hide() {
        window?.close()
        window = nil
        scene.hide()
    }
}

/// A global shortcut via Carbon, which needs no Accessibility permission.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let id: UInt32
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false
    private static var nextID: UInt32 = 1

    init?(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
        id = HotKey.nextID
        HotKey.nextID += 1
        HotKey.handlers[id] = handler
        if !HotKey.installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let which = hk.id
                DispatchQueue.main.async { HotKey.handlers[which]?() }
                return noErr
            }, 1, &spec, nil, nil)
            HotKey.installed = true
        }
        let hid = EventHotKeyID(signature: OSType(0x4D52_5452), id: id) // 'MRTR'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hid, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { HotKey.handlers[id] = nil; return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        HotKey.handlers[id] = nil
    }

    /// ⌃⌥Space. (⌥⌘Space is Finder's search window by default.)
    static func controlOptionSpace(_ handler: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: kVK_Space, modifiers: controlKey | optionKey, handler: handler)
    }

    /// ⌥Space: straight into search.
    static func optionSpace(_ handler: @escaping () -> Void) -> HotKey? {
        HotKey(keyCode: kVK_Space, modifiers: optionKey, handler: handler)
    }
}

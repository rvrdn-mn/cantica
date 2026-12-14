import AppKit
import QuartzCore

/// The edge light. Two looks:
///  * **Around the notch** (default): a soft light that outlines the notch and
///    fades out along the top edge. It lives in the menu bar area, so it never
///    sits over what you are working on.
///  * **Full frame**: a thin line around the whole screen.
///
/// To keep it cheap on battery:
///  * only small click-through strips are ever composited, never the screen;
///  * the glow is rendered once into bitmaps, and each frame only changes
///    layer opacity, and only when it actually changed;
///  * nothing ticks at all when the music stops.
final class EdgeGlow {
    private var screens: [ScreenGlow] = []
    private var last = (halo: Float(-1), core: Float(-1))

    func rebuild(style: EdgeStyle, theme: Theme, lockScreen: Bool) {
        close()
        guard style != .off else { return }
        var list = NSScreen.screens
        if style == .notch {
            // Only where there is a notch to light (or the main screen if none has one).
            let notched = list.filter { $0.safeAreaInsets.top > 0 }
            list = notched.isEmpty ? [NSScreen.main ?? list[0]] : notched
        }
        screens = list.map { ScreenGlow(screen: $0, style: style, theme: theme, lockScreen: lockScreen) }
    }

    func apply(halo: CGFloat, core: CGFloat) {
        let h = Float(halo), c = Float(core)
        let settling = (h == 0 && last.halo != 0) || (c == 0 && last.core != 0)
        // Skip invisible changes: every commit makes the window server recomposite.
        guard settling || abs(h - last.halo) > 0.004 || abs(c - last.core) > 0.004 else { return }
        last = (h, c)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        screens.forEach { $0.apply(halo: h, core: c) }
        CATransaction.commit()
    }

    func close() {
        screens.forEach { $0.close() }
        screens = []
        last = (-1, -1)
    }
}

/// Geometry of a display's edge, including the camera notch.
struct ScreenShape {
    let size: CGSize
    let notch: CGRect? // local coordinates, y up
    let builtIn: Bool

    init(screen: NSScreen) {
        size = screen.frame.size
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        builtIn = CGDisplayIsBuiltin(id) != 0
        let top = screen.safeAreaInsets.top
        if top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let w = size.width - l.width - r.width
            notch = w > 0 ? CGRect(x: (size.width - w) / 2, y: size.height - top, width: w, height: top) : nil
        } else {
            notch = nil
        }
    }

    /// Just the notch's outline: down its left side, round the bottom, up its right side.
    func notchHalo() -> CGPath {
        let W = size.width, H = size.height
        let n = notch ?? CGRect(x: W / 2 - 90, y: H - 24, width: 180, height: 24)
        let p = CGMutablePath(), r: CGFloat = 9
        p.move(to: CGPoint(x: n.minX - 8, y: H))
        p.addArc(tangent1End: CGPoint(x: n.minX, y: H), tangent2End: CGPoint(x: n.minX, y: n.minY), radius: 6)
        p.addArc(tangent1End: CGPoint(x: n.minX, y: n.minY), tangent2End: CGPoint(x: n.maxX, y: n.minY), radius: r)
        p.addArc(tangent1End: CGPoint(x: n.maxX, y: n.minY), tangent2End: CGPoint(x: n.maxX, y: H), radius: r)
        p.addArc(tangent1End: CGPoint(x: n.maxX, y: H), tangent2End: CGPoint(x: n.maxX + 8, y: H), radius: 6)
        p.addLine(to: CGPoint(x: n.maxX + 8, y: H))
        return p
    }

    /// The outline of the screen, starting at the bottom centre and heading right.
    func path() -> CGPath {
        let W = size.width, H = size.height
        let rT: CGFloat = builtIn ? 10 : 0, rB: CGFloat = builtIn ? 6 : 0
        let p = CGMutablePath()
        p.move(to: CGPoint(x: W / 2, y: 0))
        p.addArc(tangent1End: CGPoint(x: W, y: 0), tangent2End: CGPoint(x: W, y: H), radius: rB)
        p.addArc(tangent1End: CGPoint(x: W, y: H), tangent2End: CGPoint(x: 0, y: H), radius: rT)
        if let n = notch {
            let r: CGFloat = 8
            p.addLine(to: CGPoint(x: n.maxX + 0.5, y: H))
            p.addArc(tangent1End: CGPoint(x: n.maxX, y: n.minY), tangent2End: CGPoint(x: n.minX, y: n.minY), radius: r)
            p.addArc(tangent1End: CGPoint(x: n.minX, y: n.minY), tangent2End: CGPoint(x: n.minX, y: H), radius: r)
            p.addLine(to: CGPoint(x: n.minX - 0.5, y: H))
        }
        p.addArc(tangent1End: CGPoint(x: 0, y: H), tangent2End: CGPoint(x: 0, y: 0), radius: rT)
        p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: W, y: 0), radius: rB)
        p.closeSubpath()
        return p
    }
}

private final class ScreenGlow {
    private var windows: [NSWindow] = []
    private var halos: [CALayer] = []
    private var cores: [CALayer] = []

    /// Horizontal fade for the notch look: fully lit near the notch, gone by `outer`.
    struct Fade { let center: CGFloat; let inner: CGFloat; let outer: CGFloat }

    init(screen: NSScreen, style: EdgeStyle, theme: Theme, lockScreen: Bool) {
        let shape = ScreenShape(screen: screen)
        let W = shape.size.width, H = shape.size.height

        var strips: [CGRect] = []
        var fade: Fade?
        var gradient = (CGPoint.zero, CGPoint(x: W, y: H))
        switch style {
        case .notch:
            // A fine halo that hugs only the notch's curve (no light along the top edge).
            let half = (shape.notch?.width ?? 180) / 2
            let depth = (shape.notch?.height ?? 24) + 26
            strips = [CGRect(x: W / 2 - half - 34, y: H - depth, width: 2 * half + 68, height: depth)]
            fade = Fade(center: W / 2, inner: half + 2, outer: half + 22)
            gradient = (CGPoint(x: W / 2 - half, y: H), CGPoint(x: W / 2 + half, y: H))
        case .off:
            break
        }

        let scale = screen.backingScaleFactor
        let path = style == .notch ? shape.notchHalo() : shape.path()
        for r in strips where r.width > 0 && r.height > 0 {
            let (win, root) = makeOverlayWindow(frame: r.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
                                                lockScreen: lockScreen)
            root.masksToBounds = true
            func layer(width: CGFloat, blur: CGFloat, whiten: CGFloat) -> CALayer {
                let l = CALayer()
                l.frame = root.bounds
                l.contentsScale = scale
                l.contents = Self.render(path: path, rect: r, scale: scale, width: width, blur: blur,
                                         theme: theme, whiten: whiten, gradient: gradient, fade: fade)
                l.opacity = 0
                root.addSublayer(l)
                return l
            }
            halos.append(layer(width: 2.6, blur: 9, whiten: 0.1))
            cores.append(layer(width: 0.6, blur: 1.5, whiten: 0.6))
            windows.append(win)
        }
    }

    /// Draws the glowing outline (only the part inside `rect`) into a bitmap.
    static func render(path: CGPath, rect: CGRect, scale: CGFloat, width: CGFloat, blur: CGFloat,
                       theme: Theme, whiten: CGFloat, gradient: (CGPoint, CGPoint), fade: Fade?) -> CGImage? {
        let pw = Int(ceil(rect.width * scale)), ph = Int(ceil(rect.height * scale))
        guard pw > 0, ph > 0,
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        ctx.setShadow(offset: .zero, blur: blur * scale, color: NSColor.white.cgColor)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(width * 2) // half of the stroke falls off-screen
        ctx.addPath(path)
        ctx.strokePath()

        // Colour it with one gradient so the colours flow continuously.
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setBlendMode(.sourceIn)
        let colors = theme.colors.map { ($0.blended(withFraction: whiten, of: .white) ?? $0).cgColor }
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
        ctx.drawLinearGradient(grad, start: gradient.0, end: gradient.1,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

        if let fade {
            ctx.setBlendMode(.destinationIn)
            let span = 2 * fade.outer
            let a = (fade.outer - fade.inner) / span
            let alphas: [CGFloat] = [0, 0.3, 1, 1, 0.3, 0]
            let stops: [CGFloat] = [0, a * 0.55, a, 1 - a, 1 - a * 0.55, 1]
            let mask = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                  colors: alphas.map { CGColor(srgbRed: 1, green: 1, blue: 1, alpha: $0) } as CFArray,
                                  locations: stops)!
            ctx.drawLinearGradient(mask, start: CGPoint(x: fade.center - fade.outer, y: 0),
                                   end: CGPoint(x: fade.center + fade.outer, y: 0),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        return ctx.makeImage()
    }

    func apply(halo: Float, core: Float) {
        halos.forEach { $0.opacity = halo }
        cores.forEach { $0.opacity = core }
    }

    func close() {
        windows.forEach { $0.close() }
        windows = []
    }
}

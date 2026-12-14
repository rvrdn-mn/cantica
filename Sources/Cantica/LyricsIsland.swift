import AppKit
import QuartzCore

/// The lyrics strip. Under the notch it is pure black and grows out of the
/// notch itself, sized to the line, then tucks back in during gaps.
/// In the constellation style each word is a star: as a word is sung its star
/// lights up and a thread of light joins it to the last one. It never takes
/// clicks, and it fades out of the way when your pointer comes near.
final class LyricsIsland {
    private var window: NSWindow?
    private var container = CALayer()
    private var bg = CAShapeLayer()
    private var text = CATextLayer()
    private var starsHost = CALayer()
    private var lineStars: CALayer?
    private var stars: [CALayer] = []
    private var edges: [(CAShapeLayer, Int)] = []
    private var line: LyricLine?
    private var lit = -1
    private var hoverTimer: Timer?
    private var theme: Theme = .nebula
    private var style: LyricsStyle = .constellation
    private var visible = false
    private var notch = CGSize.zero // .zero when not hanging from a notch
    private var size = CGSize.zero
    private var scale: CGFloat = 2

    private let maxWidth: CGFloat = 520
    private var body: CGFloat { style == .constellation ? 50 : 26 }
    private let textRow: CGFloat = 26
    private let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private var hasNotch: Bool { notch != .zero }

    func configure(placement: LyricsPlacement, style: LyricsStyle, theme: Theme, lockScreen: Bool) {
        self.theme = theme
        self.style = style
        close()
        guard placement != .off else { return }
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = placement == .notch ? (notched ?? NSScreen.screens.first) : NSScreen.screens.first else { return }

        let f = screen.frame
        if placement == .notch, screen.safeAreaInsets.top > 0,
           let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            notch = CGSize(width: f.width - l.width - r.width, height: screen.safeAreaInsets.top)
        } else {
            notch = .zero
        }
        let h = body + notch.height
        let y: CGFloat
        switch placement {
        case .bottom: y = f.minY + 64
        default: y = hasNotch ? f.maxY - h : screen.visibleFrame.maxY - h - 8
        }
        let frame = CGRect(x: f.midX - maxWidth / 2, y: y, width: maxWidth, height: h)
        size = frame.size
        scale = screen.backingScaleFactor
        let (win, root) = makeOverlayWindow(frame: frame, lockScreen: lockScreen)

        container = CALayer()
        container.frame = root.bounds
        container.opacity = 0
        bg = CAShapeLayer()
        bg.frame = root.bounds
        bg.fillColor = NSColor.black.withAlphaComponent(hasNotch ? 1 : 0.72).cgColor
        if !hasNotch {
            bg.strokeColor = NSColor.white.withAlphaComponent(0.1).cgColor
            bg.lineWidth = 0.5
        }
        bg.path = collapsedPath()
        text = CATextLayer()
        text.contentsScale = scale
        text.alignmentMode = .center
        text.truncationMode = .end
        text.opacity = hasNotch ? 0 : 1
        text.frame = textFrame(width: maxWidth)
        starsHost = CALayer()
        starsHost.frame = CGRect(x: 0, y: textRow, width: size.width, height: body - textRow)
        starsHost.opacity = hasNotch ? 0 : 1
        container.addSublayer(bg)
        container.addSublayer(starsHost)
        container.addSublayer(text)
        root.addSublayer(container)
        window = win
        lineStars = nil
        stars = []
        edges = []

        let wasVisible = visible
        visible = false
        render(lineChanged: true)
        setVisible(wasVisible, animated: false)
    }

    /// New colours (e.g. from new cover art) without rebuilding the window.
    func setTheme(_ theme: Theme) {
        self.theme = theme
        guard window != nil else { return }
        render(lineChanged: true)
    }

    // MARK: Shape

    private func width(for s: NSAttributedString) -> CGFloat {
        let minW: CGFloat = hasNotch ? notch.width + 24 : 140
        var w = ceil(s.size().width) + 40
        if style == .constellation, let n = line?.words.count { w = max(w, CGFloat(n) * 26 + 40) }
        return max(minW, min(maxWidth - 20, w))
    }

    private func textFrame(width w: CGFloat) -> CGRect {
        CGRect(x: (size.width - w) / 2 + 16, y: (textRow - 16) / 2, width: max(0, w - 32), height: 16)
    }

    /// Black shape hanging from the top edge, with soft outward flares where it meets it.
    private func hangingPath(width w: CGFloat, bottom: CGFloat, radius r: CGFloat, flare: CGFloat) -> CGPath {
        let H = size.height, x0 = (size.width - w) / 2, x1 = x0 + w
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x0 - flare, y: H))
        p.addQuadCurve(to: CGPoint(x: x0, y: H - flare), control: CGPoint(x: x0, y: H))
        p.addLine(to: CGPoint(x: x0, y: bottom + r))
        p.addQuadCurve(to: CGPoint(x: x0 + r, y: bottom), control: CGPoint(x: x0, y: bottom))
        p.addLine(to: CGPoint(x: x1 - r, y: bottom))
        p.addQuadCurve(to: CGPoint(x: x1, y: bottom + r), control: CGPoint(x: x1, y: bottom))
        p.addLine(to: CGPoint(x: x1, y: H - flare))
        p.addQuadCurve(to: CGPoint(x: x1 + flare, y: H), control: CGPoint(x: x1, y: H))
        p.closeSubpath()
        return p
    }

    private func expandedPath(width w: CGFloat) -> CGPath {
        if hasNotch { return hangingPath(width: w, bottom: 0, radius: style == .constellation ? 18 : 13, flare: 8) }
        let r = CGRect(x: (size.width - w) / 2, y: 0, width: w, height: body)
        let c = min(body / 2, 18)
        return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
    }

    /// Tucked away inside the notch, where black on black is invisible.
    private func collapsedPath() -> CGPath {
        if hasNotch { return hangingPath(width: notch.width - 6, bottom: body + 4, radius: 6, flare: 0.01) }
        return expandedPath(width: 140)
    }

    // MARK: Visibility

    func setVisible(_ v: Bool, animated: Bool = true) {
        let v = v && window != nil
        visible = v
        hoverTimer?.invalidate()
        hoverTimer = nil
        if v {
            // Fade out of the way when the pointer approaches (cheap 4 Hz check).
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.checkHover() }
            t.tolerance = 0.15
            RunLoop.main.add(t, forMode: .common)
            hoverTimer = t
        }
        let target = width(for: (text.string as? NSAttributedString) ?? NSAttributedString())
        if hasNotch {
            if v {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                container.opacity = 1
                CATransaction.commit()
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.42 : 0)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1))
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.visible else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.container.opacity = 0
                CATransaction.commit()
            }
            bg.path = v ? expandedPath(width: target) : collapsedPath()
            text.frame = textFrame(width: target)
            text.opacity = v ? 1 : 0
            starsHost.opacity = v ? 1 : 0
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setAnimationDuration(animated ? 0.35 : 0)
            bg.path = expandedPath(width: target)
            text.frame = textFrame(width: target)
            container.opacity = v ? 1 : 0
            CATransaction.commit()
        }
    }

    func setVisibleIfNeeded(_ v: Bool) {
        if v != visible { setVisible(v) }
    }

    private func checkHover() {
        guard let win = window else { return }
        let near = win.frame.insetBy(dx: -30, dy: -30).contains(NSEvent.mouseLocation)
        let target: Float = near ? 0.06 : 1
        if container.opacity != target {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.25)
            container.opacity = target
            CATransaction.commit()
        }
    }

    // MARK: Content

    /// Show `line` with words up to `litIndex` sung. Cheap to call repeatedly.
    func show(line newLine: LyricLine?, litIndex: Int) {
        let changed = newLine?.time != line?.time || newLine?.text != line?.text
        guard changed || litIndex != lit else { return }
        line = newLine
        lit = litIndex
        if window != nil { render(lineChanged: changed) }
    }

    private func render(lineChanged: Bool) {
        let s = attributed()
        let w = width(for: s)
        CATransaction.begin()
        if lineChanged && visible {
            CATransaction.setAnimationDuration(0.32)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1))
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.22
            text.add(fade, forKey: "fade")
            text.string = s
            bg.path = expandedPath(width: w)
            text.frame = textFrame(width: w)
        } else {
            CATransaction.setDisableActions(true)
            text.string = s
        }
        CATransaction.commit()
        if style == .constellation {
            if lineChanged { buildStars(width: w) }
            light(upTo: lit)
        }
    }

    private func attributed() -> NSAttributedString {
        let s = NSMutableAttributedString()
        guard let line else { return s }
        let current = theme.accent.blended(withFraction: 0.55, of: .white) ?? .white
        for (i, w) in line.words.enumerated() {
            let color: NSColor = i < lit ? .white.withAlphaComponent(0.92) : (i == lit ? current : .white.withAlphaComponent(0.4))
            s.append(NSAttributedString(string: (i > 0 ? " " : "") + w.text,
                                        attributes: [.font: font, .foregroundColor: color]))
        }
        return s
    }

    // MARK: Constellation

    private func buildStars(width w: CGFloat) {
        if let old = lineStars {
            // Drift the old constellation up and away.
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.35)
            CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
            old.opacity = 0
            old.transform = CATransform3DMakeTranslation(0, 5, 0)
            CATransaction.commit()
        }
        lineStars = nil
        stars = []
        edges = []
        guard let line, !line.words.isEmpty else { return }

        let H = starsHost.bounds.height
        let layer = CALayer()
        layer.frame = starsHost.bounds
        let n = line.words.count
        var rng = SeededRandom(seed: SeededRandom.hash(line.text))
        let usable = min(w - 48, CGFloat(n) * 30)
        let mid = starsHost.bounds.midX
        var pts: [CGPoint] = []
        var prevY = 4 + rng.next() * (H - 8)
        for i in 0..<n {
            let x = n == 1 ? mid : mid - usable / 2 + usable * CGFloat(i) / CGFloat(n - 1) + (rng.next() - 0.5) * 6
            var y = prevY > H / 2 ? prevY - 5 - rng.next() * 7 : prevY + 5 + rng.next() * 7
            y = min(H - 4, max(4, y))
            prevY = y
            pts.append(CGPoint(x: x, y: y))
        }
        let thread = (theme.accent.blended(withFraction: 0.35, of: .white) ?? .white).cgColor
        for i in 1..<max(1, n) {
            addEdge(from: pts[i - 1], to: pts[i], dest: i, in: layer, color: thread)
            if i >= 3 && rng.next() < 0.18 { addEdge(from: pts[i - 3], to: pts[i], dest: i, in: layer, color: thread) }
        }
        for p in pts {
            let s = CALayer()
            s.bounds = CGRect(x: 0, y: 0, width: 3.5, height: 3.5)
            s.position = p
            s.cornerRadius = 1.75
            s.backgroundColor = NSColor.white.cgColor
            s.opacity = 0.2
            s.shadowColor = theme.accent.cgColor
            s.shadowRadius = 3.5
            s.shadowOpacity = 0
            s.shadowOffset = .zero
            s.contentsScale = scale
            layer.addSublayer(s)
            stars.append(s)
        }
        layer.opacity = 0
        layer.transform = CATransform3DMakeTranslation(0, -4, 0)
        starsHost.addSublayer(layer)
        lineStars = layer
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.35)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    private func addEdge(from a: CGPoint, to b: CGPoint, dest: Int, in layer: CALayer, color: CGColor) {
        let e = CAShapeLayer()
        let p = CGMutablePath()
        p.move(to: a)
        p.addLine(to: b)
        e.path = p
        e.strokeColor = color
        e.lineWidth = 0.7
        e.opacity = 0.5
        e.strokeEnd = 0
        layer.addSublayer(e)
        edges.append((e, dest))
    }

    private func light(upTo idx: Int) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        for (i, s) in stars.enumerated() {
            let on = i <= idx
            s.opacity = on ? 1 : 0.2
            s.shadowOpacity = on ? 1 : 0
            s.transform = i == idx ? CATransform3DMakeScale(1.7, 1.7, 1) : CATransform3DIdentity
        }
        for (e, dest) in edges { e.strokeEnd = dest <= idx ? 1 : 0 }
        CATransaction.commit()
    }

    func close() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        window?.close()
        window = nil
    }
}

/// Small deterministic RNG so each line always gets the same constellation.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed | 1 }
    static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
    }
}

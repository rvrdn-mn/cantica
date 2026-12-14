import AppKit
import Combine
import CoreImage
import Metal
import MetalKit
import SwiftUI

// The lock-screen scene, ported from design/lock-scene-prototype.html:
// the song's cover fills the screen under slowly moving water (Metal), and the
// line being sung is drawn over it as a constellation (SwiftUI Canvas).

/// Shared, frame-rate data that must not trigger SwiftUI updates.
final class ScenePulse {
    static let shared = ScenePulse()
    var bass: Float = 0 // 0...1, fed by the app from the analyser
}

// MARK: - Timeline (shared by the cover's ripples and the stars)

/// A tiny deterministic RNG (mulberry32, as in the prototype).
private struct Mulberry {
    private var a: UInt32
    init(_ seed: UInt32) { a = seed }
    mutating func next() -> CGFloat {
        a = a &+ 0x6D2B_79F5
        var t = a
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return CGFloat(t ^ (t >> 14)) / 4_294_967_296
    }
}

private func fnv(_ s: String) -> UInt32 {
    var h: UInt32 = 2_166_136_261
    for u in s.unicodeScalars { h ^= UInt32(u.value & 0xFFFF); h = h &* 16_777_619 }
    return h
}

private func clamp(_ v: CGFloat, _ a: CGFloat = 0, _ b: CGFloat = 1) -> CGFloat { min(b, max(a, v)) }
private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }
private func ease(_ t: CGFloat) -> CGFloat { let t = clamp(t); return 1 - pow(1 - t, 3) }
private func easeIO(_ t: CGFloat) -> CGFloat { let t = clamp(t); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }

/// One lyric line laid out as a constellation (points relative to the centre).
struct StarLayout {
    let words: [String]
    let pts: [CGPoint]
    let mags: [CGFloat]
    let field: [(p: CGPoint, s: CGFloat, ph: CGFloat)]
    let dust: [[(a: CGFloat, v: CGFloat, s: CGFloat, l: CGFloat)]]

    private static var cache: [String: StarLayout] = [:]
    private static let lock = NSLock()

    static func make(_ text: String, seed: UInt32, size: CGSize) -> StarLayout {
        let key = "\(text)|\(seed)|\(Int(size.width))"
        lock.lock(); defer { lock.unlock() }
        if let c = cache[key] { return c }
        if cache.count > 64 { cache.removeAll() }
        let words = text.split(separator: " ").map(String.init)
        let n = max(1, words.count)
        var r = Mulberry(seed)
        let RW = size.width * 0.6, RH = size.height * 0.34

        func walk() -> [CGPoint] {
            var pts = [CGPoint.zero]
            var ang = (r.next() - 0.5) * 1.4
            var k = 1
            while k < n {
                var ok: CGPoint?
                var tries = 0
                while tries < 30 && ok == nil {
                    tries += 1
                    var turn = (r.next() - 0.5) * 1.3
                    if r.next() < 0.3 { turn += (r.next() < 0.5 ? -1 : 1) * (1.4 + r.next() * 0.9) }
                    let a = ang + turn, len = 0.8 + r.next() * 1.1
                    let p = CGPoint(x: pts[k - 1].x + cos(a) * len, y: pts[k - 1].y + sin(a) * len)
                    if pts.allSatisfy({ hypot($0.x - p.x, $0.y - p.y) > 0.75 }) { ok = p; ang = a }
                }
                pts.append(ok ?? CGPoint(x: pts[k - 1].x + 1, y: pts[k - 1].y))
                k += 1
            }
            return pts
        }
        func side(_ p: CGPoint, _ q: CGPoint, _ s: CGPoint) -> Int {
            let v = (q.x - p.x) * (s.y - p.y) - (q.y - p.y) * (s.x - p.x)
            return v > 0 ? 1 : (v < 0 ? -1 : 0)
        }
        func crosses(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
            side(a, b, c) != side(a, b, d) && side(c, d, a) != side(c, d, b)
        }

        var best: [CGPoint] = [.zero]
        var bestS = -CGFloat.greatestFiniteMagnitude
        if n > 1 {
            for _ in 0..<40 {
                var pts = walk()
                let xs = pts.map(\.x), ys = pts.map(\.y)
                let w = max(xs.max()! - xs.min()!, 1), h = max(ys.max()! - ys.min()!, 1)
                let sc = min(RW / w, RH / h)
                let mx = (xs.max()! + xs.min()!) / 2, my = (ys.max()! + ys.min()!) / 2
                pts = pts.map { CGPoint(x: ($0.x - mx) * sc, y: ($0.y - my) * sc) }
                var cross = 0
                for i in 0..<(n - 1) {
                    var j = i + 2
                    while j < n - 1 {
                        if crosses(pts[i], pts[i + 1], pts[j], pts[j + 1]) { cross += 1 }
                        j += 1
                    }
                }
                var minD = CGFloat.greatestFiniteMagnitude
                for i in 0..<n { for j in (i + 1)..<n where j < n { minD = min(minD, hypot(pts[i].x - pts[j].x, pts[i].y - pts[j].y)) } }
                let fill = (w * sc) * (h * sc) / (RW * RH)
                let score = min(minD, 170) / 170 + fill * 0.8 - (cross > 1 ? 2 : CGFloat(cross) * 0.15)
                if score > bestS { bestS = score; best = pts }
            }
        }
        let mags = words.enumerated().map { k, w in
            clamp(0.7 + CGFloat(w.count) * 0.06 + (k == n - 1 ? 0.35 : 0) + (r.next() - 0.5) * 0.2, 0.7, 1.4)
        }
        var field: [(p: CGPoint, s: CGFloat, ph: CGFloat)] = []
        let xs = best.map(\.x), ys = best.map(\.y)
        let bx = (xs.min()! - 90, xs.max()! + 90), by = (ys.min()! - 70, ys.max()! + 70)
        for _ in 0..<40 where field.count < 14 {
            let p = CGPoint(x: lerp(bx.0, bx.1, r.next()), y: lerp(by.0, by.1, r.next()))
            let s = 0.5 + r.next() * 0.9, ph = r.next() * 6.28
            if best.allSatisfy({ hypot($0.x - p.x, $0.y - p.y) > 55 && hypot($0.x - p.x, $0.y + 24 - p.y) > 40 }) { field.append((p, s, ph)) }
        }
        let dust = best.map { _ in (0..<7).map { _ in
            (a: -CGFloat.pi / 2 + (r.next() - 0.5) * 2.4, v: 10 + r.next() * 34, s: 0.5 + r.next() * 1.1, l: 1.2 + r.next() * 1.4)
        } }
        let out = StarLayout(words: words, pts: best, mags: mags, field: field, dust: dust)
        cache[key] = out
        return out
    }
}

private struct LineInfo {
    let start: Double
    let length: Double
    let times: [Double]
    let layout: StarLayout
}

private func lineInfo(_ lines: [LyricLine], _ i: Int, size: CGSize) -> LineInfo? {
    guard lines.indices.contains(i), !lines[i].words.isEmpty else { return nil }
    let l = lines[i]
    let text = l.words.map(\.text).joined(separator: " ")
    let layout = StarLayout.make(text, seed: fnv(text) &+ UInt32(i) &* 7, size: size)
    return LineInfo(start: l.time, length: max(2.5, l.end - l.time), times: l.words.map(\.time), layout: layout)
}

private func currentIndex(_ lines: [LyricLine], _ t: Double) -> Int? {
    lines.lastIndex { $0.time <= t }
}

// MARK: - The cover under water (Metal)

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; float2 v; };
vertex VOut vs(uint id [[vertex_id]]) {
    float2 a[4] = { float2(-1,-1), float2(1,-1), float2(-1,1), float2(1,1) };
    VOut o; o.pos = float4(a[id], 0, 1); o.v = a[id] * 0.5 + 0.5; return o;
}
struct U { float2 res; float t; float kick; float focus; float mixB; float2 pad; float4 rip[8]; };
static float2 gmod(float2 x, float y) { return x - y * floor(x / y); }
static float hash21(float2 p) { return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
static float3 cov(texture2d<float> sh, texture2d<float> so, sampler s, float2 q) {
    return mix(so.sample(s, q).rgb, sh.sample(s, q).rgb, 0.82);
}
static float sdBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}
static float3 soft5(texture2d<float> t, sampler s, float2 q, float o) {
    return (t.sample(s, q).rgb + t.sample(s, q + float2(o, 0)).rgb + t.sample(s, q - float2(o, 0)).rgb
          + t.sample(s, q + float2(0, o)).rgb + t.sample(s, q - float2(0, o)).rgb) * 0.2;
}
static float3 prism(texture2d<float> sh, texture2d<float> so, sampler s, float2 q, float2 ca) {
    return float3(cov(sh, so, s, q + ca).r, cov(sh, so, s, q).g, cov(sh, so, s, q - ca).b);
}
fragment float4 fs(VOut in [[stage_in]], constant U& u [[buffer(0)]],
                   texture2d<float> shA [[texture(0)]], texture2d<float> soA [[texture(1)]],
                   texture2d<float> shB [[texture(2)]], texture2d<float> soB [[texture(3)]]) {
    constexpr sampler s(address::clamp_to_edge, filter::linear);
    float2 v = in.v;
    float2 p = float2(v.x, 1.0 - v.y) * u.res;
    float2 disp = float2(0.0);
    float crest = 0.0;
    for (int i = 0; i < 8; i++) {
        float4 r = u.rip[i];
        float age = u.t - r.z;
        if (age < 0.0 || age > 6.0 || r.w <= 0.0) continue;
        float2 d = p - r.xy; float dist = length(d) + 1e-3;
        float x = dist - age * 210.0;
        float env = exp(-x * x / (2.0 * 110.0 * 110.0)) * exp(-age * 0.8) * r.w * smoothstep(0.0, 40.0, dist);
        float ph = x * 0.055;
        disp += d / dist * sin(ph) * env * (u.pad.x < 0.5 ? 5.0 : 16.0);
        crest += pow(max(0.0, cos(ph)), 6.0) * env;
    }
    float t = u.t;
    if (u.pad.x < 0.5) {
        // Gallery: the cover, sharp and small, floating over a deep blur of itself.
        float asp = u.res.x / u.res.y;
        float2 drift = float2(sin(t * 0.031), cos(t * 0.027)) * 0.02;
        float2 bq = (p + disp * 0.25 - u.res * 0.5) / (max(u.res.x, u.res.y) * 1.3) + 0.5 + drift;
        float3 bg = mix(soft5(soA, s, bq, 0.03), soft5(soB, s, bq, 0.03), u.mixB);
        bg = mix(float3(dot(bg, float3(0.299, 0.587, 0.114))), bg, 1.2) * 0.40;
        float side = u.res.y * 0.20 * (1.0 + 0.004 * u.kick);
        float2 cc = float2(u.res.x * 0.5, u.res.y * 0.31) + float2(sin(t * 0.07), cos(t * 0.06)) * 3.0;
        float2 dp = p - cc;
        float rad = side * 0.07;
        float d = sdBox(dp, float2(side * 0.5), rad);
        float shadow = 1.0 - smoothstep(-20.0, side * 0.45, sdBox(dp - float2(0.0, side * 0.08), float2(side * 0.5), rad));
        bg *= 1.0 - 0.55 * shadow;
        float2 cq = dp / side + 0.5;
        float3 cover = mix(shA.sample(s, cq).rgb, shB.sample(s, cq).rgb, u.mixB);
        cover += 0.04 * (1.0 - smoothstep(0.0, 0.7, length(cq - float2(0.2, 0.15)))); // a faint sheen
        float inside = 1.0 - smoothstep(-0.8, 0.8, d);
        float3 col = mix(bg, cover, inside);
        col += float3(1.0, 0.96, 0.9) * crest * 0.015 * (1.0 - inside);
        col *= mix(1.0, 0.7, smoothstep(0.45, 1.05, length((v - 0.5) * float2(asp, 1.0) * 0.9)));
        col += (hash21(p + fract(t) * 91.0) - 0.5) * 0.018; // fine film grain
        float a = smoothstep(0.10, 0.26, v.y);
        return float4(max(col, 0.0) * a, a);
    }
    disp += float2(sin(p.y * 0.010 + t * 0.5) + 0.5 * sin(p.y * 0.027 - t * 0.33 + p.x * 0.004),
                   0.6 * cos(p.x * 0.008 + t * 0.4) + 0.35 * sin(p.x * 0.019 + p.y * 0.006 - t * 0.27)) * 3.5;
    float S = max(u.res.x, u.res.y) * 1.04 * (1.0 + 0.006 * u.kick);
    float2 c0 = u.res * 0.5 + float2(sin(t * 0.05) * 14.0, cos(t * 0.043) * 10.0);
    float2 q = (p + disp - c0) / S + 0.5;
    float2 ca = disp / S * 0.12;
    float3 col = mix(prism(shA, soA, s, q, ca), prism(shB, soB, s, q, ca), u.mixB);
    col = pow(col, float3(1.12)) * (0.86 + 0.05 * u.kick);
    col = col / (1.0 + col * 0.55) * 1.25;
    col += float3(1.0, 0.95, 0.88) * crest * 0.06;
    // Caustics: light dancing over the cover like the floor of a pool (approved option C).
    float2 sv = float2(v.x, 1.0 - v.y); float asp = u.res.x / u.res.y;
    float2 pp = gmod(sv * float2(asp, 1.0) * 6.28 * 1.1, 6.28) - 250.0; float2 ii = pp; float cc = 1.0; float inten = 0.005;
    for (int n = 0; n < 5; n++) {
        float tt = t * 0.22 * (1.0 - (3.5 / float(n + 1)));
        ii = pp + float2(cos(tt - ii.x) + sin(tt + ii.y), sin(tt - ii.y) + cos(tt + ii.x));
        cc += 1.0 / length(float2(pp.x / (sin(ii.x + tt) / inten), pp.y / (cos(ii.y + tt) / inten)));
    }
    cc /= 5.0; cc = 1.17 - pow(cc, 1.4); float caus = pow(abs(cc), 8.0);
    col += float3(0.85, 0.93, 1.0) * caus * 0.16 * smoothstep(0.2, 0.9, sv.y + 0.25);
    col *= 0.78; // one even, calm level (no bands)
    float2 vv = (v - 0.5) * float2(1.0, 1.0);
    col *= mix(1.0, 0.72, smoothstep(0.35, 0.85, length(vv))); // soft round vignette
    col += (hash21(p + fract(t) * 91.0) - 0.5) * 0.012;
    // Clear at the bottom so the lock screen's own password field always shows.
    float a = smoothstep(0.10, 0.26, v.y);
    return float4(max(col, 0.0) * a, a);
}
"""

/// The cover, full screen, under calm moving water, with ripples where words land.
final class CoverView: MTKView, MTKViewDelegate {
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var texA: (MTLTexture, MTLTexture)?
    private var texB: (MTLTexture, MTLTexture)?
    private var fadeStart: CFTimeInterval = 0
    private let start = CACurrentMediaTime()
    private var kick: Float = 0
    weak var model: PanelModel?

    init(frame: CGRect) {
        let dev = MTLCreateSystemDefaultDevice()
        super.init(frame: frame, device: dev)
        colorPixelFormat = .bgra8Unorm
        framebufferOnly = true
        layer?.isOpaque = false
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        preferredFramesPerSecond = 30
        delegate = self
        guard let dev else { return }
        do {
            let lib = try dev.makeLibrary(source: shaderSource, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "vs")
            d.fragmentFunction = lib.makeFunction(name: "fs")
            d.colorAttachments[0].pixelFormat = colorPixelFormat
            pipeline = try dev.makeRenderPipelineState(descriptor: d)
            queue = dev.makeCommandQueue()
        } catch {
            Diag.log("full-screen shader failed: \(error)")
        }
    }

    required init(coder: NSCoder) { fatalError() }

    /// New cover: build its sharp and soft textures, then cross-fade to it.
    func setCover(_ image: NSImage?) {
        guard let device, let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        DispatchQueue.global(qos: .utility).async {
            let ci = CIImage(cgImage: cg)
            let scale = 1024 / max(ci.extent.width, ci.extent.height)
            let base = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let ext = base.extent
            let ctx = CIContext()
            let loader = MTKTextureLoader(device: device)
            func tex(_ sigma: Double) -> MTLTexture? {
                let img = base.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: ext)
                guard let out = ctx.createCGImage(img, from: ext) else { return nil }
                return try? loader.newTexture(cgImage: out, options: [.SRGB: false])
            }
            guard let sharp = tex(0.4), let soft = tex(14) else { return }
            DispatchQueue.main.async {
                if self.texA == nil {
                    self.texA = (sharp, soft)
                } else {
                    if let b = self.texB { self.texA = b } // finish any fade in progress
                    self.texB = (sharp, soft)
                    self.fadeStart = CACurrentMediaTime()
                }
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let pipeline, let queue, let model, let texA0 = texA,
              let rpd = currentRenderPassDescriptor, let drawable = currentDrawable,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) else { return }
        let now = CACurrentMediaTime()
        let clock = Float(now - start)
        var a = texA0
        var b = texB ?? texA0
        var mixB: Float = 0
        if let tb = texB {
            mixB = Float(min(1, (now - fadeStart) / 1.4))
            if mixB >= 1 { texA = tb; texB = nil; a = tb; b = tb; mixB = 0 }
        }
        kick = max(ScenePulse.shared.bass, kick * 0.85)

        // Ripples where the current and previous lines' words have landed.
        let size = bounds.size
        let songT = model.time(at: Date())
        var rip = [Float](repeating: 0, count: 32)
        var focus: Float = 0
        if let cur = currentIndex(model.lines, songT) {
            focus = Float(clamp(CGFloat(songT - model.lines[0].time) / 1.2))
            var n = 0
            for i in [cur, cur - 1] {
                guard let L = lineInfo(model.lines, i, size: size) else { continue }
                var k = min(L.times.count, L.layout.pts.count) - 1
                while k >= 0 && n < 8 {
                    let since = songT - L.times[k]
                    if since >= 0 && since <= 6 {
                        let p = L.layout.pts[k]
                        rip[n * 4] = Float(size.width / 2 + p.x)
                        rip[n * 4 + 1] = Float(size.height * 0.585 + p.y)
                        rip[n * 4 + 2] = clock - Float(since)
                        rip[n * 4 + 3] = k == L.times.count - 1 ? 1.5 : 0.9
                        n += 1
                    }
                    k -= 1
                }
            }
        }
        // Old water look only if asked for: defaults write com.rvrdn.cantica waterScene -bool true
        let style: Float = UserDefaults.standard.bool(forKey: "waterScene") ? 1 : 0
        var u: [Float] = [Float(size.width), Float(size.height), clock, kick, focus, mixB, style, 0] + rip
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: u.count * MemoryLayout<Float>.size, index: 0)
        enc.setFragmentTexture(a.0, index: 0)
        enc.setFragmentTexture(a.1, index: 1)
        enc.setFragmentTexture(b.0, index: 2)
        enc.setFragmentTexture(b.1, index: 3)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }
}

// MARK: - The stars (Canvas)

private let tint = Color(red: 1, green: 0.95, blue: 0.87)

struct StarsView: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / model.sceneFPS, paused: !model.isPlaying)) { tl in
            Canvas { ctx, size in
                StarDrawing(model: model, size: size, now: tl.date).draw(&ctx)
            }
            .drawingGroup() // rasterised on the GPU
        }
    }
}

private struct StarDrawing {
    let model: PanelModel
    let size: CGSize
    let now: Date
    private var s: CGFloat { size.width / 1512 }
    private var CX: CGFloat { size.width / 2 }
    private var CY: CGFloat { size.height * 0.585 }

    func draw(_ g: inout GraphicsContext) {
        let t = model.time(at: now)
        let clock = now.timeIntervalSinceReferenceDate
        drawSky(&g, clock)
        guard let cur = currentIndex(model.lines, t) else { return }
        if let prev = lineInfo(model.lines, cur - 1, size: size) { drawLine(&g, prev, t, ghost: true) }
        if let L = lineInfo(model.lines, cur, size: size) { drawLine(&g, L, t, ghost: false) }
    }

    private func drawSky(_ g: inout GraphicsContext, _ clock: Double) {
        var r = Mulberry(21)
        let c = CGFloat(clock.truncatingRemainder(dividingBy: 100_000))
        for _ in 0..<90 {
            let x = r.next() * size.width, y = r.next() * size.height, sz = 0.5 + r.next() * 0.9
            let p = r.next() * 6.28, f = 0.3 + r.next() * 1.2
            let a = 0.06 + 0.16 * (0.5 + 0.5 * sin(c * f + p))
            let px = (x + c * 2 * sz).truncatingRemainder(dividingBy: size.width)
            g.fill(Path(CGRect(x: px, y: y, width: sz, height: sz)), with: .color(Color(red: 0.94, green: 0.96, blue: 1).opacity(a)))
        }
    }

    private func glow(_ g: inout GraphicsContext, _ p: CGPoint, _ r: CGFloat, _ a: CGFloat) {
        guard a > 0, r > 0 else { return }
        g.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
               with: .radialGradient(Gradient(stops: [.init(color: tint.opacity(a), location: 0),
                                                      .init(color: tint.opacity(a * 0.32), location: 0.25),
                                                      .init(color: tint.opacity(0), location: 1)]),
                                     center: p, startRadius: 0, endRadius: r))
    }

    private func spikes(_ g: inout GraphicsContext, _ p: CGPoint, _ len: CGFloat, _ a: CGFloat) {
        guard a > 0.01, len >= 2 else { return }
        let arms: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(1, 0, len, 1), (0, 1, len, 1), (0.707, 0.707, len * 0.38, 0.7), (0.707, -0.707, len * 0.38, 0.7)]
        for (dx, dy, l, w) in arms {
            let a0 = CGPoint(x: p.x - dx * l, y: p.y - dy * l), b0 = CGPoint(x: p.x + dx * l, y: p.y + dy * l)
            var path = Path(); path.move(to: a0); path.addLine(to: b0)
            g.stroke(path, with: .linearGradient(Gradient(colors: [tint.opacity(0), tint.opacity(a), tint.opacity(0)]),
                                                 startPoint: a0, endPoint: b0), lineWidth: w)
        }
    }

    private func sparkle(_ g: inout GraphicsContext, _ c: CGPoint, _ r: CGFloat, _ a: CGFloat) {
        guard a > 0 else { return }
        let p = r * 0.13
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + p, y: c.y - p))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + p, y: c.y + p))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - p, y: c.y + p))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - p, y: c.y - p))
        g.fill(path, with: .color(.white.opacity(a)))
    }

    private func clean(_ w: String) -> String {
        var x = w.lowercased()
        while let l = x.last, ".,!?;:\"".contains(l) { x.removeLast() }
        return x
    }

    private func bigAlpha(_ k: Int, _ cur: Int, _ t: Double, _ times: [Double]) -> CGFloat {
        if k == cur { return 1 }
        if k == cur - 1, cur < times.count { return 1 - ease(CGFloat((t - times[cur]) / 0.3)) }
        return 0
    }

    private func drawLine(_ g: inout GraphicsContext, _ L: LineInfo, _ t: Double, ghost: Bool) {
        let words = L.layout.words
        let n = min(words.count, L.layout.pts.count, L.times.count)
        guard n > 0 else { return }
        let local = CGFloat(t - L.start), LINE = CGFloat(L.length), EXIT: CGFloat = 0.9
        var cur = -1
        if !ghost { for k in 0..<n where L.times[k] <= t { cur = k } }
        let enter = ease(local / 0.9)
        let ex = easeIO((local - (LINE - EXIT)) / EXIT)
        let gq = clamp((local - LINE) / (LINE * 0.85))
        let starA = enter * lerp(1, 0.3, ex) * (1 - ease(gq))
        let lineA = enter * lerp(1, 0.12, ex) * (1 - ease(gq))
        let textA = enter * (1 - ex)
        guard starA > 0.005 else { return }
        let rise = (18 * ex + 34 * gq) * s
        let zoom = 1 + (1 - enter) * 0.04 - 0.05 * gq
        let P = L.layout.pts.prefix(n).map { CGPoint(x: CX + $0.x * zoom, y: CY + $0.y * zoom - rise) }
        let e = ghost ? 0 : CGFloat(ScenePulse.shared.bass)

        // field stars
        for f in L.layout.field {
            let a = (0.25 + 0.2 * sin(CGFloat(t) * 1.3 + f.ph)) * starA * ease((local - 0.3) / 1.2)
            let c = CGPoint(x: CX + f.p.x * zoom, y: CY + f.p.y * zoom - rise)
            g.fill(Path(ellipseIn: CGRect(x: c.x - f.s, y: c.y - f.s, width: f.s * 2, height: f.s * 2)),
                   with: .color(Color(red: 1, green: 0.97, blue: 0.93).opacity(a)))
        }

        // edges: stop short of each star; sketched faintly, then drawn in light with a comet head
        if n > 1 {
            for k in 1..<n {
                let a = P[k - 1], b = P[k]
                let len = max(1, hypot(b.x - a.x, b.y - a.y)), ux = (b.x - a.x) / len, uy = (b.y - a.y) / len, gap: CGFloat = 11
                let a2 = CGPoint(x: a.x + ux * gap, y: a.y + uy * gap), b2 = CGPoint(x: b.x - ux * gap, y: b.y - uy * gap)
                let sk = ease((local - 0.05 - CGFloat(k) * 0.07) / 0.8)
                var sketch = Path(); sketch.move(to: a2); sketch.addLine(to: CGPoint(x: lerp(a2.x, b2.x, sk), y: lerp(a2.y, b2.y, sk)))
                g.stroke(sketch, with: .color(.white.opacity(0.16 * sk * lineA)), style: StrokeStyle(lineWidth: 0.7, lineCap: .round, dash: [2, 5]))
                let pr = ease(CGFloat(t - L.times[k] + 0.34) / 0.34)
                if pr > 0 {
                    let h = CGPoint(x: lerp(a2.x, b2.x, pr), y: lerp(a2.y, b2.y, pr))
                    var lit = Path(); lit.move(to: a2); lit.addLine(to: h)
                    g.stroke(lit, with: .color(Color(red: 1, green: 0.98, blue: 0.94).opacity(0.62 * lineA)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                    if pr < 1 {
                        let tl = min(60, len * pr)
                        let tail = CGPoint(x: h.x - ux * tl, y: h.y - uy * tl)
                        var c = Path(); c.move(to: tail); c.addLine(to: h)
                        g.stroke(c, with: .linearGradient(Gradient(colors: [tint.opacity(0), tint.opacity(0.95 * lineA)]),
                                                          startPoint: tail, endPoint: h), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        glow(&g, h, 14, 0.9 * lineA)
                    }
                }
            }
        }

        // stars
        for k in 0..<n {
            let p = P[k], m = L.layout.mags[k]
            let pop = ease((local - 0.1 - CGFloat(k) * 0.08) / 0.6)
            let lit = clamp(CGFloat(t - L.times[k]) / 0.12)
            let since = CGFloat(t - L.times[k])
            let isCur = k == cur
            let flare = since >= 0 ? exp(-since * 3.2) : 0
            let tw = 0.82 + 0.18 * sin(CGFloat(t) * 2.1 + CGFloat(k) * 1.9)
            let A = pop * starA * tw
            let r = (2.2 * m + 2.2 * lit + 5 * flare + (isCur ? 1.4 + 2 * e : 0)) * pop
            glow(&g, p, (12 + 34 * flare + (isCur ? 20 + 10 * e : 0) + 8 * m * lit) * pop, (0.1 + 0.22 * lit + 0.4 * flare) * A)
            spikes(&g, p, (8 * m * lit + 40 * flare + (isCur ? 22 + 8 * e : 0)) * pop, (0.25 * lit + 0.5 * flare) * A)
            sparkle(&g, p, r * 2, (0.45 + 0.55 * lit) * A)
            let core = max(0.8, r * 0.26)
            g.fill(Path(ellipseIn: CGRect(x: p.x - core, y: p.y - core, width: core * 2, height: core * 2)), with: .color(.white.opacity((0.75 + 0.25 * lit) * A)))

            if !ghost && since >= 0 && since < 1.3 { // one ring as the word lands
                let q = since / 1.3, rr = 9 + 52 * ease(q)
                g.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)),
                         with: .color(tint.opacity(0.4 * (1 - q) * (1 - q) * textA)), lineWidth: 1)
            }
            if isCur {
                let rr = 15 + 2.5 * e
                g.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)),
                         with: .color(.white.opacity(0.22 * lit * textA)), lineWidth: 0.8)
            }

            // the small name under the star
            let bigA = ghost ? 0 : bigAlpha(k, cur, t, L.times)
            let la = (0.38 + 0.4 * lit) * pop * (1 - bigA) * textA
            if la > 0.01 {
                var lg = g
                lg.addFilter(.shadow(color: .black.opacity(0.55), radius: 4))
                lg.draw(Text(clean(words[k])).font(.system(size: 12.5, weight: .medium)).tracking(0.5)
                            .foregroundColor(.white.opacity(la)), at: CGPoint(x: p.x, y: p.y + 25), anchor: .bottom)
            }

            // dust drifting off each star as the line leaves
            let age = local - (LINE - EXIT)
            if age > 0 {
                for d in L.layout.dust[k] {
                    let q = age / d.l
                    guard q < 1 else { continue }
                    let dx = cos(d.a) * d.v * age, dy = sin(d.a) * d.v * age - 6 * age * age
                    let rr = d.s * (1 - q * 0.5)
                    g.fill(Path(ellipseIn: CGRect(x: p.x + dx - rr, y: p.y + dy - rr, width: rr * 2, height: rr * 2)),
                           with: .color(tint.opacity(0.7 * (1 - q) * min(1, age * 4))))
                }
            }
        }

        // the word being sung: big, bold, letters arriving one after another
        guard !ghost, cur >= 0 else { return }
        for k in max(0, cur - 1)...cur {
            let a = bigAlpha(k, cur, t, L.times) * textA
            guard a > 0.01 else { continue }
            let leaving = k < cur
            let word = clean(words[k])
            let fontSize = 72 * s * (1 + (leaving ? 0 : 0.02 * e))
            let font = Font.system(size: fontSize, weight: .semibold)
            let letters = word.map { g.resolve(Text(String($0)).font(font).foregroundColor(.white)) }
            let widths = letters.map { $0.measure(in: size).width - 1.5 * s }
            let total = widths.reduce(0, +), half = total / 2
            let cx = clamp(P[k].x, half + 70 * s, size.width - half - 70 * s)
            let by = bigY(P, k, cx, half) - (leaving ? (1 - a) * 14 : 0)
            var x0 = cx - half
            for (i, letter) in letters.enumerated() {
                let li = leaving ? 1 : ease(CGFloat(t - L.times[k] - Double(i) * 0.035) / 0.38)
                if li > 0.01 {
                    var lg = g
                    lg.opacity = a * li
                    let blur = (1 - li) * 10 + (leaving ? (1 - a) * 8 : 0)
                    if blur > 0.3 { lg.addFilter(.blur(radius: blur)) }
                    lg.addFilter(.shadow(color: Color(red: 1, green: 0.94, blue: 0.86).opacity(0.35 * a), radius: 15))
                    lg.draw(letter, at: CGPoint(x: x0, y: by + (1 - li) * 18), anchor: .bottomLeading)
                }
                x0 += widths[i]
            }
        }
    }

    /// Put the big word above its star unless that would sit on a line, then try below.
    private func bigY(_ P: [CGPoint], _ k: Int, _ x: CGFloat, _ half: CGFloat) -> CGFloat {
        let cands = [P[k].y - 38 * s, P[k].y + 86 * s]
        var best = cands[0], bestS = CGFloat.greatestFiniteMagnitude
        for (ci, by) in cands.enumerated() {
            let l = x - half - 10, r = x + half + 10, top = by - 58 * s, bot = by + 14 * s
            var hits: CGFloat = 0
            if P.count > 1 {
                for i in 1..<P.count { for st in 0...24 {
                    let f = CGFloat(st) / 24
                    let px = lerp(P[i - 1].x, P[i].x, f), py = lerp(P[i - 1].y, P[i].y, f)
                    if px > l && px < r && py > top && py < bot { hits += 1 }
                } }
            }
            for i in P.indices where i != k && P[i].x > l && P[i].x < r && P[i].y > top && P[i].y < bot + 20 { hits += 6 }
            let sc = hits + CGFloat(ci) * 0.5 + (top < 240 * s ? 50 : 0) + (bot > size.height - 130 * s ? 50 : 0)
            if sc < bestS { bestS = sc; best = by }
        }
        return best
    }
}

/// When the song has no synced lyrics: its name, large and quiet, where the stars would be.
private struct NoLyricsTitle: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        VStack(spacing: 8) {
            Text(model.title).font(.system(size: 54, weight: .semibold)).tracking(-1)
            Text(model.artist).font(.system(size: 20, weight: .medium)).opacity(0.7)
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 20)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 120)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: 60)
        .opacity(model.lines.isEmpty && !model.title.isEmpty ? 1 : 0)
        .animation(.easeInOut(duration: 0.6), value: model.lines.isEmpty)
    }
}

// MARK: - Window

/// Shows the scene over the lock screen, or full screen on the desktop
/// What sits over the moving cover: the constellation (gone while paused).
struct SceneOverlay: View {
    @ObservedObject var model: PanelModel
    let interactive: Bool

    var body: some View {
        ZStack {
            StarsView(model: model)
                .opacity(model.isPlaying ? 1 : 0) // paused: gone, not frozen half-lit
                .animation(.easeInOut(duration: 0.6), value: model.isPlaying)
            NoLyricsTitle(model: model)
        }
    }
}

/// ("Full-screen lyrics"; Esc or a click closes it).
final class LockSceneWindow {
    private var window: SceneWindow?
    private var cover: CoverView?
    private var model: PanelModel?
    private var observer: AnyCancellable?
    private var shownArt: NSImage?
    private var mouseMonitor: Any?
    private var returnTimer: Timer?

    private final class SceneWindow: NSWindow {
        var onClose: (() -> Void)?
        override var canBecomeKey: Bool { onClose != nil }
        override func keyDown(with e: NSEvent) {
            if e.keyCode == 53 { onClose?() }
            else { super.keyDown(with: e) }
        }
        override func mouseDown(with e: NSEvent) { onClose?() }
    }

    var isShowing: Bool { window != nil }

    func show(model: PanelModel, on screen: NSScreen, lockScreen: Bool, onClose: (() -> Void)? = nil) {
        guard window == nil else { return }
        // The scene covers YouTube's video, and YouTube doesn't allow playing unseen.
        if YouTubePlayer.shared.isPlaying { YouTubePlayer.shared.send(.pause) }
        self.model = model
        let f = screen.frame
        let win = SceneWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.onClose = onClose
        win.ignoresMouseEvents = onClose == nil
        win.level = onClose == nil ? .mainMenu : NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false
        win.animationBehavior = .none

        let root = NSView(frame: CGRect(origin: .zero, size: f.size))
        let cv = CoverView(frame: root.bounds)
        cv.autoresizingMask = [.width, .height]
        cv.model = model
        root.addSubview(cv)
        let stars = NSHostingView(rootView: SceneOverlay(model: model, interactive: onClose != nil)
            .frame(width: f.width, height: f.height).ignoresSafeArea())
        stars.sizingOptions = []
        stars.frame = root.bounds
        stars.autoresizingMask = [.width, .height]
        root.addSubview(stars)
        win.contentView = root
        cover = cv
        window = win
        sync()

        // Follow the song: new cover, play/pause, frame rate.
        observer = model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.sync() }
        }

        win.alphaValue = 0
        if onClose != nil {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        } else {
            win.orderFrontRegardless()
        }
        if lockScreen {
            LockScreen.adopt(win)
            // Reaching for the mouse means "let me sign in": step aside, come back when idle.
            mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .keyDown]) { [weak self] _ in
                self?.stepAside()
            }
        }
        fade(to: 1, 0.8)
    }

    private func fade(to a: CGFloat, _ d: TimeInterval) {
        guard let win = window else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = d
            win.animator().alphaValue = a
        }
    }

    private func stepAside() {
        if (window?.alphaValue ?? 0) > 0.5 { fade(to: 0, 0.35) }
        returnTimer?.invalidate()
        let t = Timer(timeInterval: 12, repeats: false) { [weak self] _ in self?.fade(to: 1, 1.2) }
        RunLoop.main.add(t, forMode: .common)
        returnTimer = t
    }

    private func sync() {
        guard let model, let cover else { return }
        if model.artwork !== shownArt { shownArt = model.artwork; cover.setCover(model.artwork) }
        cover.isPaused = !model.isPlaying
        cover.preferredFramesPerSecond = Int(model.sceneFPS)
    }

    func hide() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m) }
        mouseMonitor = nil
        returnTimer?.invalidate()
        observer?.cancel()
        observer = nil
        window?.close()
        window = nil
        cover = nil
        shownArt = nil
    }
}

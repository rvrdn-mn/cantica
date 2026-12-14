import Accelerate
import CoreAudio
import Foundation

/// Snapshot of the music, all values roughly 0...1.
struct Features {
    var level: Float = 0
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    /// Increments on every detected beat; compare with your last seen value.
    var beatCount: Int = 0
    var beatStrength: Float = 0
    var silent = true
}

/// Turns raw audio into smooth, self-normalising features with a cheap FFT.
/// Runs on the audio queue; readers call `snapshot()` from any thread.
/// All buffers are allocated once, so the audio path never allocates.
final class Analyzer {
    var sampleRate: Float = 48_000
    /// Seconds between analyses. Raised on battery and in Low Power Mode.
    var interval: Float = 0.033
    /// Called (on the audio queue) when sound starts after a silence.
    var onWake: (() -> Void)?

    private let n = 1024
    private let half = 512
    private let log2n: vDSP_Length = 10
    private let fft: FFTSetup
    private let window, ring, frame, real, imag, mags, prevSpec: UnsafeMutablePointer<Float>
    private var ringPos = 0
    private var filled = 0
    private var sinceAnalysis: Float = 0
    private var fluxHistory: [Float] = []
    private var lastBeat: Double = 0
    private var peak = (level: Float(0.02), bass: Float(0.02), mid: Float(0.02), high: Float(0.02))
    private var silentFor: Float = 0

    private var f = Features()
    private let lock = NSLock()

    init() {
        fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        func buffer(_ count: Int) -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
            p.initialize(repeating: 0, count: count)
            return p
        }
        window = buffer(n); ring = buffer(n); frame = buffer(n)
        real = buffer(half); imag = buffer(half); mags = buffer(half); prevSpec = buffer(half)
        vDSP_hann_window(window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        fluxHistory.reserveCapacity(46)
    }

    deinit {
        vDSP_destroy_fftsetup(fft)
        [window, ring, frame, real, imag, mags, prevSpec].forEach { $0.deallocate() }
    }

    /// Forget the last song; call before the audio stream starts.
    func reset() {
        lock.lock(); f = Features(); lock.unlock()
        filled = 0; silentFor = 0; sinceAnalysis = 0
    }

    func snapshot() -> Features {
        lock.lock(); defer { lock.unlock() }
        return f
    }

    func process(_ list: UnsafePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = abl.first, let data = first.mData else { return }
        let channels = Int(max(1, first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        let second = abl.count > 1 ? abl[1].mData?.assumingMemoryBound(to: Float.self) : nil

        for i in 0..<frames {
            var s = samples[i * channels]
            if channels > 1 { s = 0.5 * (s + samples[i * channels + 1]) }
            else if let second { s = 0.5 * (s + second[i]) }
            ring[ringPos] = s
            ringPos = (ringPos + 1) & (n - 1)
        }
        filled = min(n, filled + frames)
        sinceAnalysis += Float(frames) / sampleRate
        if filled == n && sinceAnalysis >= interval {
            analyze(dt: sinceAnalysis)
            sinceAnalysis = 0
        }
    }

    private func analyze(dt: Float) {
        // unwrap ring buffer into time order, apply window
        let tail = n - ringPos
        frame.update(from: ring + ringPos, count: tail)
        (frame + tail).update(from: ring, count: ringPos)
        var rms: Float = 0
        vDSP_rmsqv(frame, 1, &rms, vDSP_Length(n))
        vDSP_vmul(frame, 1, window, 1, frame, 1, vDSP_Length(n))

        var split = DSPSplitComplex(realp: real, imagp: imag)
        frame.withMemoryRebound(to: DSPComplex.self, capacity: half) {
            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
        }
        vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvabs(&split, 1, mags, 1, vDSP_Length(half))
        var scale = Float(2) / Float(n)
        vDSP_vsmul(mags, 1, &scale, mags, 1, vDSP_Length(half))

        let binHz = sampleRate / Float(n)
        func band(_ lo: Float, _ hi: Float) -> Float {
            let a = max(1, Int(lo / binHz)), b = min(n / 2 - 1, Int(hi / binHz))
            guard b >= a else { return 0 }
            var s: Float = 0
            vDSP_meanv(mags + a, 1, &s, vDSP_Length(b - a + 1))
            return s
        }
        let raw = (level: rms, bass: band(25, 160), mid: band(160, 2200), high: band(2200, 11000))

        // spectral flux on the lower spectrum for beats
        var flux: Float = 0
        let fluxBins = Int(4000 / binHz)
        for i in 1..<fluxBins {
            let v = sqrtf(mags[i])
            let d = v - prevSpec[i]
            if d > 0 { flux += d * (Float(i) * binHz < 200 ? 2 : 1) }
            prevSpec[i] = v
        }
        fluxHistory.append(flux)
        if fluxHistory.count > 45 { fluxHistory.removeFirst() }
        let mean = fluxHistory.reduce(0, +) / Float(fluxHistory.count)
        let std = sqrtf(fluxHistory.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(fluxHistory.count))

        let decay = powf(0.5, dt / 6)
        func norm(_ v: Float, _ p: inout Float) -> Float {
            p = max(v, p * decay, 0.0005)
            return powf(min(1, v / p), 1.5)
        }
        let now = CFAbsoluteTimeGetCurrent()
        let isSilent = rms < 0.002
        silentFor = isSilent ? silentFor + dt : 0

        lock.lock()
        let wasSilent = f.silent
        let targets = (norm(raw.level, &peak.level), norm(raw.bass, &peak.bass),
                       norm(raw.mid, &peak.mid), norm(raw.high, &peak.high))
        func smooth(_ cur: Float, _ target: Float) -> Float {
            let k: Float = target > cur ? 0.6 : 0.15
            return cur + (target - cur) * (1 - powf(1 - k, dt * 60))
        }
        let gate: Float = isSilent ? 0 : 1
        f.level = smooth(f.level, targets.0 * gate)
        f.bass = smooth(f.bass, targets.1 * gate)
        f.mid = smooth(f.mid, targets.2 * gate)
        f.high = smooth(f.high, targets.3 * gate)
        f.beatStrength *= powf(0.03, dt)
        if !isSilent && fluxHistory.count > 12 && flux > mean + max(std * 1.5, mean * 0.4) && now - lastBeat > 0.25 {
            f.beatCount &+= 1
            f.beatStrength = min(1, max(0.3, (flux - mean) / (std * 4 + 1e-4)))
            lastBeat = now
        }
        f.silent = silentFor > 1.5
        lock.unlock()

        if wasSilent && !isSilent { onWake?() }
    }
}

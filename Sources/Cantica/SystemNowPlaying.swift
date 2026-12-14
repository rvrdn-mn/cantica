import AppKit

/// What macOS itself says is playing (the "Now Playing" in Control Centre), so
/// any browser works, Zen and Firefox included. Since macOS 15.4 only Apple's
/// own tools may read it, so a tiny helper (Helper/NowPlayingHelper.m) runs
/// inside /usr/bin/perl and streams JSON lines. If it ever breaks, this simply
/// reports nothing and the rest of the app carries on as before.
final class SystemNowPlaying {
    static let shared = SystemNowPlaying()

    struct State: Equatable {
        var bundle: String      // the app playing (a browser for web media)
        var title: String
        var artist: String
        var duration: Double
        var elapsed: Double     // at `at`
        var at: Date
        var playing: Bool
        var artURL: URL?

        var position: Double { playing ? elapsed + Date().timeIntervalSince(at) : elapsed }
        /// Music and Spotify are read directly; this covers everything else.
        var isNative: Bool { bundle == "com.apple.Music" || bundle == "com.spotify.client" }
    }

    private(set) var state: State?
    var onChange: (State?) -> Void = { _ in }

    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var failures = 0
    /// When the helper last wrote anything, noted on the pipe's own thread: a busy
    /// main thread must never make a healthy helper look stuck.
    private let heardLock = NSLock()
    private var heardAt = Date()
    private var lastLine: Date {
        get { heardLock.lock(); defer { heardLock.unlock() }; return heardAt }
        set { heardLock.lock(); heardAt = newValue; heardLock.unlock() }
    }
    private var watchdog: Timer?

    /// Running and reporting (it repeats itself every 10 s).
    var isHealthy: Bool { process != nil && Date().timeIntervalSince(lastLine) < 30 }

    private var helperPath: String? { Bundle.main.path(forResource: "NowPlayingHelper", ofType: "dylib") }

    func start() {
        guard process == nil, let helper = helperPath, failures < 5 else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", """
            use DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
            my $s = DynaLoader::dl_find_symbol($l, "np_main") or die "no np_main";
            DynaLoader::dl_install_xsub("main::np_main", $s); np_main();
            """, helper]
        // A clean environment: perl runs with Cantica's permissions, so variables
        // like PERL5OPT, PERL5LIB or DYLD_* from outside must never reach it.
        p.environment = ["NOWPLAYING_HELPER": "1", "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if !d.isEmpty { self?.lastLine = Date() }
            DispatchQueue.main.async { self?.received(d) }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.process === proc else { return }
                Diag.log("now-playing helper stopped (\(proc.terminationStatus))")
                self.process = nil
                self.failures += 1
                if self.state != nil { self.state = nil; self.onChange(nil) }
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(self.failures * 3)) { self.start() }
            }
        }
        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
            Diag.log("now-playing helper started")
            lastLine = Date()
            startWatchdog()
        } catch {
            Diag.log("now-playing helper failed to start: \(error)")
            failures = 5
        }
    }

    /// MediaRemote commands: 0 play, 1 pause, 2 toggle, 4 next, 5 previous.
    func send(_ command: PlayerCommand) {
        let line: String
        switch command {
        case .playPause: line = "cmd 2"
        case .pause: line = "cmd 1"
        case .next: line = "cmd 4"
        case .previous: line = "cmd 5"
        case let .seek(t): line = String(format: "seek %.2f", max(0, t))
        default: return
        }
        input?.write(Data((line + "\n").utf8))
    }

    /// The helper repeats itself every 10 s; silence for 25 s means it is stuck: restart it
    /// (checked every 5 s, so a stuck helper is back within about half a minute).
    private func startWatchdog() {
        watchdog?.invalidate()
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            guard let self, let p = self.process, Date().timeIntervalSince(self.lastLine) > 25 else { return }
            Diag.log("now-playing helper went quiet; restarting it")
            self.process = nil
            p.terminate()
            self.start()
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        watchdog = t
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { parse(obj) }
        }
    }

    private func parse(_ o: [String: Any]) {
        if let e = o["error"] as? String { Diag.log("now-playing helper: \(e)"); return }
        failures = 0
        let bundle = (o["parent"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (o["bundle"] as? String ?? "")
        let title = o["title"] as? String ?? ""
        guard !title.isEmpty else {
            if state != nil { state = nil; onChange(nil) }
            return
        }
        let num = { (k: String) in (o[k] as? NSNumber)?.doubleValue ?? 0 }
        let ts = num("timestamp")
        var s = State(bundle: bundle, title: title, artist: o["artist"] as? String ?? "", duration: num("duration"),
                      elapsed: num("elapsed"), at: ts > 0 ? Date(timeIntervalSince1970: ts) : Date(),
                      playing: (o["playing"] as? NSNumber)?.boolValue ?? false || num("rate") > 0, artURL: nil)
        if s.title == state?.title, s.artist == state?.artist { s.artURL = state?.artURL }
        if let b64 = o["artwork"] as? String, let d = Data(base64Encoded: b64) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("np-art-\(abs((s.title + s.artist).hashValue)).img")
            if (try? d.write(to: url)) != nil { s.artURL = url }
        }
        if s.title != state?.title || s.playing != state?.playing || s.bundle != state?.bundle {
            Diag.log("system now playing: \(s.bundle) playing=\(s.playing) \(s.title) — \(s.artist)")
        }
        state = s
        onChange(s)
    }
}

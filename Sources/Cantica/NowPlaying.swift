import AppKit

struct Track: Equatable {
    var app: String
    var title: String
    var artist: String
    var duration: Double // seconds
    var artURL: URL? = nil // known cover location (YouTube thumbnails)
}

/// Knows what Spotify or Apple Music is playing and where the playhead is.
/// Event driven: the players broadcast changes, and we only ask them for the
/// exact position when something changes (plus a slow resync for seeks).
final class NowPlaying {
    static let changed = Notification.Name("com.rvrdn.cantica.nowPlayingChanged")

    private(set) var track: Track?
    private(set) var isPlaying = false
    /// True when macOS refused to let us ask Spotify / Music (Automation permission).
    private(set) var automationDenied = false
    private var position: Double = 0
    private var positionAt = CFAbsoluteTimeGetCurrent()
    private var resync: Timer?
    private let queue = Player.scriptQueue
    private var inFlight = false
    private var pending = false
    private var pendingHint: Hint?
    private var fromBroadcast = false
    private var stateKnown = false

    /// Which player `isPlaying` refers to (may be set even when the track isn't known).
    private(set) var app: String?
    /// Spotify or Music is open.
    private(set) var playerRunning = false
    /// Last thing that went wrong asking a player, for the menu.
    private(set) var lastError: String?
    /// Something detected outside Spotify / Music (a YouTube tab); used when neither is playing.
    private(set) var browser: BrowserMusic.State?
    private var browserAt = CFAbsoluteTimeGetCurrent()
    /// The browser reading, unless nobody has confirmed it for a while. Every
    /// source re-reports at least every 10 s, so an older one is a leftover
    /// (a reader that stopped) and must not put a long-gone song on the notch.
    private var freshBrowser: BrowserMusic.State? {
        guard let b = browser else { return nil }
        if CFAbsoluteTimeGetCurrent() - browserAt > 25 {
            Diag.log("ignoring a stale browser reading: \(b.track.title)")
            browser = nil
            return nil
        }
        return b
    }

    /// Where the browser's playhead is now (its reading may be a while old).
    private var browserPosition: Double {
        guard let b = browser else { return 0 }
        return (b.position ?? 0) + (b.playing ? CFAbsoluteTimeGetCurrent() - browserAt : 0)
    }
    /// Latest state of a YouTube tab. Used whenever Spotify / Music isn't playing.
    func setBrowser(_ s: BrowserMusic.State?, force: Bool = false) {
        let had = browser
        browser = s
        browserAt = CFAbsoluteTimeGetCurrent()
        let nativePlaying = isPlaying && (app == "Music" || app == "Spotify")
        guard !nativePlaying || force else { return }
        guard let s else {
            if had != nil { refresh() } // fall back to Music / Spotify, or nothing
            return
        }
        let sameSong = track?.title == s.track.title && track?.artist == s.track.artist
        track = sameSong && (track?.artURL != nil) && s.track.artURL == nil ? track : s.track
        isPlaying = s.playing
        position = s.position ?? (sameSong ? currentTime : 0)
        positionAt = CFAbsoluteTimeGetCurrent()
        app = s.track.app // "YouTube" or "Apple Music" (the web player)
        stateKnown = true
        playerRunning = true
        NotificationCenter.default.post(name: NowPlaying.changed, object: self)
    }

    /// A player is open but we couldn't learn whether it is playing.
    var stateUnknown: Bool { playerRunning && !stateKnown }

    /// While lyrics are on screen we resync often to catch seeks; otherwise rarely.
    var precise = false {
        didSet { if precise != oldValue { scheduleResync() } }
    }
    /// Songs are queued in the notch: re-read the real playhead every 2 s, because
    /// a seek made in the player itself (its scrubber, Control Center) isn't
    /// announced, and a jump to the end would otherwise let its Autoplay in first.
    var watchingQueue = false {
        didSet {
            guard watchingQueue != oldValue else { return }
            // Just queued: the playhead may be stale by up to 30 s, so read it now.
            if watchingQueue { refresh() } else { scheduleResync() }
        }
    }

    private let players: [(bundle: String, name: String, notification: String)] = [
        ("com.spotify.client", "Spotify", "com.spotify.client.PlaybackStateChanged"),
        ("com.apple.Music", "Music", "com.apple.Music.playerInfo"),
    ]

    /// Seconds since a player last told us its real playhead.
    var readingAge: Double { CFAbsoluteTimeGetCurrent() - positionAt }

    /// Current playhead in seconds, extrapolated between queries.
    var currentTime: Double {
        isPlaying ? position + (CFAbsoluteTimeGetCurrent() - positionAt) : position
    }

    func start() {
        if Demo.isOn { startDemo(); return }
        let dnc = DistributedNotificationCenter.default()
        for p in players {
            let app = p.name
            dnc.addObserver(forName: Notification.Name(p.notification), object: nil, queue: .main) { [weak self] note in
                self?.refresh(hint: Self.parse(note.userInfo, app: app))
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            // Only care when one of the players quits.
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let self, let id = app?.bundleIdentifier, self.players.contains(where: { $0.bundle == id }) else { return }
            self.refresh()
        }
        refresh()
    }

    private func running(_ bundle: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty
    }

    typealias Hint = (Track, Bool, Double?)

    /// The players also broadcast the song and state with each change, which
    /// works even without the Automation permission.
    private static func parse(_ info: [AnyHashable: Any]?, app: String) -> Hint? {
        guard let info, let name = info["Name"] as? String, !name.isEmpty else { return nil }
        let state = (info["Player State"] as? String ?? "").lowercased()
        let artist = info["Artist"] as? String ?? ""
        let ms = ((info["Total Time"] ?? info["Duration"]) as? NSNumber)?.doubleValue ?? 0
        let pos = (info["Playback Position"] as? NSNumber)?.doubleValue
        return (Track(app: app, title: name, artist: artist, duration: ms / 1000), state == "playing", pos)
    }

    /// Ask the running players (never launches one) what they are doing.
    /// The Apple Events go out on a background queue so a slow player can't stall the UI.
    func refresh(hint: Hint? = nil) {
        if Demo.isOn { NotificationCenter.default.post(name: NowPlaying.changed, object: self); return }
        let names = players.filter { running($0.bundle) }.map(\.name)
        guard !names.isEmpty else { apply([], hint: hint, anyRunning: false); return }
        if inFlight {
            pending = true
            if let hint { pendingHint = hint }
            return
        }
        inFlight = true
        queue.async { [weak self] in
            let results = names.map(Self.query)
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                self.apply(results, hint: hint, anyRunning: true)
                if self.pending {
                    self.pending = false
                    let h = self.pendingHint
                    self.pendingHint = nil
                    self.refresh(hint: h)
                }
            }
        }
    }

    private func apply(_ results: [QueryResult], hint: Hint?, anyRunning: Bool) {
        let before = (track: track, playing: isPlaying, time: currentTime, at: CFAbsoluteTimeGetCurrent())
        var best: (track: Track?, playing: Bool, position: Double, app: String)?
        var errors: [String] = []
        var denied = false
        for r in results {
            if r.denied { denied = true }
            if let e = r.error { errors.append("\(r.app): \(e)") }
            guard let playing = r.playing else { continue }
            if best == nil || (playing && !best!.playing) || (playing == best!.playing && best!.track == nil && r.track != nil) {
                best = (r.track, playing, r.position ?? 0, r.app)
            }
        }
        automationDenied = denied
        lastError = errors.first
        playerRunning = anyRunning

        if let h = hint {
            if best == nil {
                // Fall back to the broadcast; estimate the playhead if it wasn't included.
                best = (h.0, h.1, h.2 ?? (h.0 == track ? currentTime : 0), h.0.app)
            } else if best!.track == nil, best!.app == h.0.app {
                best!.track = h.0
                if let p = h.2 { best!.position = p }
            }
        }

        if (best == nil || best?.playing == false), let b = freshBrowser {
            stateKnown = true
            fromBroadcast = false
            track = b.track
            isPlaying = b.playing
            position = browserPosition
            app = b.track.app
        } else if let b = best {
            fromBroadcast = results.isEmpty || results.allSatisfy { $0.playing == nil }
            stateKnown = true
            track = b.track ?? (b.app == track?.app ? track : nil) // keep a title the broadcast gave us
            isPlaying = b.playing
            position = b.position
            app = b.app
        } else if anyRunning && fromBroadcast && stateKnown {
            // Open but unreadable: keep what its broadcasts told us.
        } else {
            stateKnown = false
            fromBroadcast = false
            track = nil
            isPlaying = false
            position = 0
            app = nil
        }
        positionAt = results.first(where: { $0.app == app })?.at ?? CFAbsoluteTimeGetCurrent()
        smooth(before)
        scheduleResync()
        NotificationCenter.default.post(name: NowPlaying.changed, object: self)
    }

    /// A fresh reading of the same song within ~0.1 s of where we already were
    /// is ignored (no line flicker); real seeks still jump at once.
    private func smooth(_ b: (track: Track?, playing: Bool, time: Double, at: CFAbsoluteTime)) {
        guard isPlaying, b.playing, let t = track, let old = b.track, t.title == old.title, t.artist == old.artist else { return }
        let predicted = b.time + (positionAt - b.at)
        let drift = position - predicted
        if abs(drift) < 0.12 {
            position = predicted
        } else if abs(drift) > 2 {
            Diag.log("position jump \(String(format: "%+.1f", drift)) s in \(t.title)")
        }
    }

    // MARK: Demo

    private func startDemo() {
        track = Demo.current.track
        isPlaying = true
        position = 0
        positionAt = CFAbsoluteTimeGetCurrent()
        app = "Demo"
        stateKnown = true
        playerRunning = true
        NotificationCenter.default.post(name: NowPlaying.changed, object: self)
    }

    /// The demo "player": play/pause, skip and seek act on the made-up songs.
    func demo(_ cmd: PlayerCommand) {
        switch cmd {
        case .playPause:
            position = currentTime
            isPlaying.toggle()
        case .next, .previous:
            Demo.index = (Demo.index + (cmd.isNext ? 1 : Demo.songs.count - 1)) % Demo.songs.count
            track = Demo.current.track
            position = 0
            isPlaying = true
        case let .seek(t):
            position = t
        default:
            break
        }
        positionAt = CFAbsoluteTimeGetCurrent()
        NotificationCenter.default.post(name: NowPlaying.changed, object: self)
    }

    /// Loops the demo song.
    func demoTick() {
        guard Demo.isOn, isPlaying, let d = track?.duration, currentTime >= d else { return }
        demo(.next)
    }

    private func scheduleResync() {
        resync?.invalidate()
        // Also keep checking while a player is open but we couldn't read it.
        guard isPlaying || stateUnknown else { return }
        let interval = QueueHandoff.resyncInterval(precise: precise, watchingQueue: watchingQueue)
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.refresh() }
        t.tolerance = interval / 3
        RunLoop.main.add(t, forMode: .common)
        resync = t
    }

    private struct QueryResult {
        let app: String
        var playing: Bool?
        var position: Double?
        var track: Track?
        var error: String?
        var denied = false
        var at = CFAbsoluteTimeGetCurrent() // when the player answered
    }

    /// Runs on `queue`. Each part is read separately so one failure (say, the
    /// current track) doesn't hide the rest. The state is compared inside
    /// AppleScript, so localised or raw constant text doesn't matter.
    private static func query(_ app: String) -> QueryResult {
        var r = QueryResult(app: app)
        let du = app == "Spotify" ? "(duration of t) / 1000" : "duration of t"
        let source = """
        tell application "\(app)"
            try
                set out to ((player state is playing) as string)
            on error errMsg number errNum
                return "error‖" & errNum & "‖" & errMsg
            end try
            try
                set out to out & "‖" & ((player position) as string)
            on error
                set out to out & "‖"
            end try
            try
                set t to current track
                set out to out & "‖" & (name of t) & "‖" & (artist of t) & "‖" & ((\(du)) as string)
            on error errMsg number errNum
                set out to out & "‖‖‖‖" & errNum & " " & errMsg
            end try
            return out
        end tell
        """
        var error: NSDictionary?
        let asked = CFAbsoluteTimeGetCurrent()
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        // The playhead was read partway through the round trip (not when the
        // answer arrived, nor when the UI gets to it): split the difference.
        r.at = (asked + CFAbsoluteTimeGetCurrent()) / 2
        if let error {
            let code = error[NSAppleScript.errorNumber] as? Int ?? 0
            let msg = error[NSAppleScript.errorMessage] as? String ?? ""
            r.denied = code == -1743
            r.error = "error \(code) \(msg)"
            NSLog("Cantica: asking \(app) failed: \(code) \(msg)")
            return r
        }
        guard let out = result?.stringValue else { r.error = "no answer"; return r }
        let parts = out.components(separatedBy: "‖")
        if parts.first == "error" {
            let code = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            r.denied = code == -1743
            r.error = "error \(parts.dropFirst().joined(separator: " "))"
            NSLog("Cantica: asking \(app) failed: \(r.error!)")
            return r
        }
        let state = parts[0].lowercased()
        r.playing = state == "true" || state == "playing" || state.contains("kpsp")
        let num = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) }
        if parts.count > 1 { r.position = num(parts[1]) }
        if parts.count >= 5, !parts[2].isEmpty {
            r.track = Track(app: app, title: parts[2], artist: parts[3], duration: num(parts[4]) ?? 0)
        } else if parts.count >= 6 {
            r.error = "error \(parts[5])"
        }
        return r
    }
}

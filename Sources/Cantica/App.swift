import AppKit
import Combine
import IOKit.pwr_mgt
import IOKit.ps
import QuartzCore
import ServiceManagement
import SwiftUI

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
        app.run()
    }
}

private let powerSourceChanged = Notification.Name("com.rvrdn.cantica.powerChanged")
private func powerCallback(_: UnsafeMutableRawPointer?) {
    NotificationCenter.default.post(name: powerSourceChanged, object: nil)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let nowPlaying = NowPlaying()
    private let tap = AudioTap()
    private let glow = EdgeGlow()
    private let island = LyricsIsland()
    private let panel = NotchPanel()
    private let hotspot = NotchHotspot()
    private let lockCard = LockCard()
    private var hotKey: HotKey?
    private var searchKey: HotKey?
    private var statusItem: NSStatusItem!
    let prefs = PrefsModel()
    private lazy var settingsWindow = PrefsWindow(title: "Settings", size: CGSize(width: 460, height: 640)) { [unowned self] in
        NSHostingView(rootView: SettingsView(model: self.prefs))
    }
    private lazy var setupWindow = PrefsWindow(title: "") { [unowned self] in
        NSHostingView(rootView: SetupView(model: self.prefs))
    }

    private var link: CADisplayLink?
    private var lastTick = CACurrentMediaTime()
    private var halo: CGFloat = 0
    private var core: CGFloat = 0
    private var testUntil = 0.0

    private var lines: [LyricLine] = []
    private var lyricsTrack: Track?
    private var lyricsState = "—"
    private var lyricTimer: Timer?
    private var lyricOffset: Double = 0
    private var artwork: NSImage?

    private var levelTimer: Timer?
    private var toastTimer: Timer?
    private var volumeTimer: Timer?
    private var volumeSend: Timer?
    private var youtubeTimer: Timer?

    private var locked = false
    private var asleep = false
    private var onBattery = false
    private var tapError: String?
    private var activity: NSObjectProtocol?

    /// Locked, but allowed (and able) to draw over the lock screen.
    private var onLockScreen: Bool { locked && settings.lockScreen && LockScreen.isAvailable }
    /// Whether anything should be on screen at all.
    private var showing: Bool { !pausedByUser && !asleep && (!locked || onLockScreen) }
    /// "Pause Cantica" in the menu: everything off until Resume (or the app is opened again).
    private var pausedByUser = false

    private func setPausedByUser(_ v: Bool) {
        guard v != pausedByUser else { return }
        pausedByUser = v
        Diag.log(v ? "paused by you" : "resumed")
        if v { YouTubePlayer.shared.pause() }
        presenceChanged()
    }

    /// Opening the app again (Spotlight, Launchpad, Finder) while it runs: resume and show the player.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        setPausedByUser(false)
        DispatchQueue.main.async { [weak self] in self?.togglePanelOpen() }
        return false
    }

    private func togglePanelOpen() {
        guard showing, !locked, !panel.isExpanded else { return }
        refreshExtras()
        setPanel(.expanded)
    }
    private var lowPower: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    private var notchScreen: NSScreen? { NSScreen.screens.first { $0.safeAreaInsets.top > 0 } }

    // MARK: Launch

    func applicationDidFinishLaunching(_ note: Notification) {
        if !Diag.isOn { Diag.erase() } // an older version kept a log by default: remove it
        Diag.log("launched")
        if !Demo.isOn {
            SystemNowPlaying.shared.onChange = { [weak self] st in self?.systemNowPlayingChanged(st) }
            SystemNowPlaying.shared.start()
            CallMonitor.shared.onChange = { [weak self] on in self?.callChanged(on) }
            CallMonitor.shared.start()
            YouTubePlayer.shared.onChange = { [weak self] st in self?.inAppYouTubeChanged(st) }
            YouTubePlayer.shared.onEnded = { [weak self] t in self?.inAppYouTubeEnded(t) }
            YouTubePlayer.shared.onOpenNotch = { [weak self] in self?.togglePanelOpen() }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Cantica")
        statusItem.button?.appearsDisabled = true
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        openAtLoginOnFirstRun()
        setUpPanel()
        if Demo.isOn {
            Player.demoHandler = { [weak self] cmd in self?.nowPlaying.demo(cmd) }
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.nowPlaying.demoTick() }
            RunLoop.main.add(t, forMode: .common)
            DistributedNotificationCenter.default().addObserver(forName: .init("com.rvrdn.cantica.demo"), object: nil,
                                                                queue: .main) { [weak self] n in
                self?.demoCommand(n.object as? String ?? "")
            }
            if CommandLine.arguments.contains("--lockscene") { // preview the lock-screen scene on the desktop
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.demoCommand("lockscene") }
            }
        }
        rebuildOverlays()
        updateHotKey()
        setUpPrefs()
        if !settings.setupDone && !CommandLine.arguments.contains("--selftest") && !CommandLine.arguments.contains("--stress") && !Demo.isOn {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.showSetup() }
        }
        if CommandLine.arguments.contains("--stress") { // open … --args --stress [minutes]
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.startStressTest() }
        }
        if CommandLine.arguments.contains("--probe") { // open … --args --probe: which action leaves work running
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, !selfTestOn else { return }
                selfTestOn = true
                Task { @MainActor in await self.runProbe(); selfTestOn = false }
            }
        }
        if CommandLine.arguments.contains("--selftest") { // open … --args --selftest: run it without the menu
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.startSelfTest() }
        }

        tap.analyzer.onWake = { [weak self] in
            DispatchQueue.main.async {
                self?.wake()
                self?.startYouTubeWatch()
            }
        }
        AudioTap.observeOutputChanges { [weak self] in
            guard let self, self.tap.isRunning else { return }
            self.tap.restart()
        }

        let nc = NotificationCenter.default
        nc.addObserver(forName: NowPlaying.changed, object: nil, queue: .main) { [weak self] _ in self?.nowPlayingChanged() }
        nc.addObserver(forName: Settings.changed, object: nil, queue: .main) { [weak self] _ in self?.settingsChanged() }
        nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensMaybeChanged()
        }
        nc.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in self?.updatePower() }
        nc.addObserver(forName: powerSourceChanged, object: nil, queue: .main) { [weak self] _ in self?.updatePower() }
        if let src = IOPSNotificationCreateRunLoopSource(powerCallback, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }

        // Lock screen: keep going over it if allowed. Display asleep: stop everything.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.setLocked(true) }
        dnc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.setLocked(false) }
        let wnc = NSWorkspace.shared.notificationCenter
        wnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.setAsleep(true) }
        wnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.setAsleep(false) }

        updatePower()
        nowPlaying.start()
        ensureTap()
        restoreDuck() // a quit during a call left the music turned down
    }

    func applicationWillTerminate(_ note: Notification) {
        tap.stopAndWait()
    }

    /// It is meant to live in the background, so start with the Mac by default.
    /// Runs once; the menu item turns it off.
    private func openAtLoginOnFirstRun() {
        guard !Demo.isOn else { return }
        let key = "loginItemSetUp"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }

    private func rebuildOverlays() {
        screenKey = Self.currentScreenKey() // built for these displays: a later notice for the same ones changes nothing
        guard showing else {
            Diag.log("overlays off (asleep=\(asleep) locked=\(locked))")
            setPanel(.hidden) // nothing to show: don't keep the island's views (and meter) live
            glow.close()
            island.close()
            panel.detach()
            hotspot.detach()
            lockCard.hide()
            stopLevels()
            return
        }
        glow.rebuild(style: inCall ? .off : settings.edge, theme: settings.theme, lockScreen: onLockScreen)
        // On the lock screen the card carries the lyrics instead of the strip.
        island.configure(placement: onLockScreen ? .off : settings.lyrics, style: .line, // stars belong to the lock screen
                         theme: settings.theme, lockScreen: onLockScreen)
        if locked {
            panel.detach()
            hotspot.detach()
            Diag.log("hotspot detached (locked)")
        } else if let screen = notchScreen ?? NSScreen.main {
            panel.attach(to: screen)
            hotspot.attach(to: screen)
            Diag.log("hotspot attached, notch=\(panel.model.hasNotch)")
        } else {
            Diag.log("no screen for the notch")
        }
        glow.apply(halo: halo, core: core)
        syncModels()
        updateLockCard()
        setPanel(restingMode)
    }

    // MARK: Listening (only while it can matter)

    /// Listening is opt-in: it starts only after "Allow" under "Hear the music"
    /// (Setup), so macOS never asks about audio on its own. Anyone who used an
    /// earlier version and already allowed it ("audioAllowed") counts as opted in.
    private var audioOptedIn: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "audioOptIn") || d.bool(forKey: "audioAllowed")
    }

    private var wantsTap: Bool {
        guard showing, !Demo.isOn, !probeOff.contains("tap"), audioOptedIn else { return false }
        let visuals = settings.edge != .off || settings.island
        // To notice a browser tab starting to play, unless the system Now Playing reader
        // (which covers every browser) is working: then listening while paused only costs battery.
        if settings.youtube && BrowserMusic.anyRunning && !nowPlaying.isPlaying && !SystemNowPlaying.shared.isHealthy { return true }
        guard visuals else { return false }
        return !settings.musicOnly || nowPlaying.isPlaying || cantTellWhatsPlaying
    }

    /// A player is open but we couldn't read it (no Automation access, or the
    /// query failed). Then we can't tell music from other sound, so react to any.
    private var cantTellWhatsPlaying: Bool {
        nowPlaying.automationDenied || nowPlaying.stateUnknown
    }

    /// The tap keeps the audio hardware busy, so it only runs while music plays.
    private func ensureTap(retry: Bool = false) {
        if wantsTap {
            if tap.isRunning { tap.keep(); return } // calls off a stop that was waiting
            guard tapError == nil || retry else { return }
            tap.start { [weak self] error in
                guard let self else { return }
                if let error { self.tapError = error.localizedDescription; return }
                self.tapError = nil
                UserDefaults.standard.set(true, forKey: "audioAllowed")
            }
        } else if tap.isRunning {
            tap.stop(after: 15) // the gap between two songs doesn't tear it down and rebuild it
        }
    }

    // MARK: Render loop (only runs while there is something to show)

    private func wake() {
        guard showing, settings.edge != .off, !probeOff.contains("glow") else { return }
        if link == nil {
            let l = (NSScreen.main ?? NSScreen.screens[0]).displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
            lastTick = CACurrentMediaTime()
        }
        let fps: Float = lowPower ? 12 : (onBattery ? 20 : 30)
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: fps, preferred: fps)
        link?.isPaused = false
    }

    private func sleepLoop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.1, now - lastTick))
        lastTick = now

        var f = tap.isRunning ? tap.analyzer.snapshot() : Features()
        let playing = nowPlaying.isPlaying
        if (tapError != nil || !audioOptedIn) && playing {
            // No audio access (refused, or never allowed): breathe gently instead of reacting.
            let b = Float(0.5 + 0.5 * sin(now * 2.2))
            f = Features(level: 0.3 + 0.3 * b, bass: 0.3 * b, mid: 0.3, high: 0.2, beatCount: 0, beatStrength: 0, silent: false)
        }
        if Demo.isOn && playing { f = Demo.features(at: now) }
        let testing = now < testUntil
        if testing {
            let b = Float(0.5 + 0.5 * sin(now * 5))
            f = Features(level: 0.4 + 0.5 * b, bass: 0.6 * b, mid: 0.4, high: 0.3, beatCount: f.beatCount, beatStrength: 0, silent: false)
        }
        // If we can't tell what is playing, react to any sound rather than nothing.
        let musicGate = playing || cantTellWhatsPlaying || !settings.musicOnly // (the setting last: read 30× a second)
        let active = showing && settings.edge != .off && (testing || (!f.silent && musicGate))
        let g = settings.strength.gain
        let level = CGFloat(f.level), bass = CGFloat(f.bass), beat = CGFloat(f.beatStrength)
        let haloT = active ? g * min(1, 0.12 + 0.45 * level + 0.35 * bass + 0.3 * beat) : 0
        let coreT = active ? g * min(1, 0.3 + 0.45 * max(level, bass) + 0.25 * beat) : 0
        func follow(_ cur: CGFloat, _ target: CGFloat) -> CGFloat {
            let k: CGFloat = target > cur ? 0.45 : (active ? 0.1 : 0.06)
            return cur + (target - cur) * (1 - pow(1 - k, dt * 60))
        }
        ScenePulse.shared.bass = f.bass
        halo = follow(halo, haloT)
        core = follow(core, coreT)
        glow.apply(halo: halo, core: core)

        if !active && halo < 0.005 && core < 0.005 {
            halo = 0
            core = 0
            glow.apply(halo: 0, core: 0)
            sleepLoop()
        }
    }

    // MARK: Notch island & player

    private func setUpPanel() {
        let m = panel.model
        m.send = { [weak self] cmd in self?.send(cmd) }
        m.search = { [weak self] q, source in self?.search(q, source) }
        m.playResult = { [weak self] r in self?.playResult(r) }
        m.saved = SavedSongs.shared.items
        m.toggleSaved = { [weak self] in self?.toggleSaved() }
        m.removeSaved = { [weak self, weak m] r in
            SavedSongs.shared.remove(r)
            m?.saved = SavedSongs.shared.items
            self?.updateSavedMark()
        }
        m.fullScreen = { [weak self] in self?.showFullScreenLyrics() }
        m.enterSearch = { [weak self] in
            self?.panel.model.query = ""
            self?.panel.model.results = []
            self?.panel.model.notice = nil
            self?.panel.model.showCharts = false
            self?.panel.model.openChart = nil
            // Search the app that's playing.
            if let self { self.panel.model.source = self.currentKind == .spotify ? .spotify : (self.currentKind == .youtube ? .youtube : .music) }
            if self?.panel.model.source == .youtube { YouTubePlayer.shared.warm() }
            self?.setPanel(.search)
        }
        m.close = { [weak self] in self?.collapsePanel() }
        m.openAppleMusic = { [weak self] in
            self?.collapsePanel()
            if let url = URL(string: "music://music.apple.com/browse") { NSWorkspace.shared.open(url) }
        }
        m.loadPlaylists = { [weak m] in Player.playlists { m?.playlists = $0 } }
        m.loadSuggestions = { [weak self] in self?.loadSuggestions() }
        m.openInYouTube = { YouTubePlayer.shared.openInBrowser() }
        m.loadMeaning = { [weak self] in self?.loadMeaning() }
        m.playAll = { [weak self, weak m] list in
            guard let self, let m, let first = list.first else { return }
            m.queue = Array(list.dropFirst().prefix(50)) // the rest follow in order
            self.prepareQueue()
            self.updateQueueTimer()
            self.playResult(first)
        }
        m.closeYouTube = { [weak self] in
            YouTubePlayer.shared.stop()
            self?.nowPlaying.refresh() // back to Music / Spotify
        }
        m.sourceChanged = { src in if src == .youtube { YouTubePlayer.shared.warm() } }
        m.loadSaveTargets = { [weak self] in self?.loadSaveTargets() }
        m.saveTo = { [weak self] t in self?.save(to: t, create: false) }
        m.saveToNew = { [weak self] name in self?.save(to: .init(id: "", name: name), create: true) }
        m.loadChartList = { [weak self] src in self?.loadChartList(src) }
        m.openChartSongs = { [weak self] c in self?.openChart(c) }
        m.searchCharts = { [weak m] q, src in
            Task { @MainActor in
                let found = await Charts.search(q, source: src)
                guard let m, m.query.trimmingCharacters(in: .whitespaces) == q, m.source == src else { return }
                m.chartMatches = found
            }
        }
        m.enqueue = { [weak self, weak m] r in
            guard let m, !m.queue.contains(where: { $0.id == r.id }) else { return }
            m.queue.append(r)
            Lyrics.prefetch(Track(app: "Music", title: r.kind == .youtube ? BrowserMusic.parse(title: r.title, url: "").title : r.title,
                                  artist: r.artist, duration: 0)) // ready before it plays
            self?.prepareQueue()
            self?.updateQueueTimer()
            m.flash = "Added to queue"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if m.flash == "Added to queue" { m.flash = nil } }
        }
        m.dequeue = { [weak self, weak m] r in m?.queue.removeAll { $0.id == r.id }; self?.updateQueueTimer() }
        // The keyboard's Next plays the queue while it has songs (taken before the player sees it).
        MediaKeyTap.shared.onNext = { [weak self] in
            guard let self else { return }
            if !self.playNextQueued(reason: "media key") { self.send(.next) } // emptied meanwhile
        }
        queueWatch = m.$queue.map(\.isEmpty).removeDuplicates().sink { empty in MediaKeyTap.shared.setActive(!empty) }
        m.loadPlaylistTracks = { [weak m] name in Player.playlistTracks(name) { m?.playlistTracks = $0 } }
        panel.onOutsideClick = { [weak self] in self?.collapsePanel() }
        hotspot.onClick = { [weak self] in self?.togglePanel() }
        hotspot.onHover = { [weak self] inside in self?.pointerInNotch = inside; self?.hoverUpdate() }
        panel.onPointer = { [weak self] inside in self?.pointerInPanel = inside; self?.hoverUpdate() }
        hotspot.onSwipe = { [weak self] d in self?.send(d > 0 ? .next : .previous) }
        hotspot.onScroll = { [weak self] dy in self?.scrollVolume(dy) }
    }

    /// What the panel shows when nobody is interacting with it.
    private var restingMode: PanelModel.Mode {
        showing && !locked && !inCall && settings.island && panel.model.hasNotch && nowPlaying.isPlaying && nowPlaying.track != nil
            ? .island : .hidden
    }

    private func setPanel(_ mode: PanelModel.Mode) {
        // Nothing opens over the lock screen (a hotkey, a search or a pick can still arrive then).
        if mode == .expanded || mode == .search, locked { Diag.log("panel: not opening while locked"); return }
        if mode != .expanded { hoverOpened = false }
        // Closed: nobody is about to pick a YouTube result, so its preloaded page can go.
        if mode != .expanded && mode != .search { YouTubePlayer.shared.releaseWarm() }
        if panel.model.mode != mode { Diag.log("panel \(panel.model.mode) -> \(mode)") }
        panel.set(mode)
        hotspot.setWide(mode == .island)
        updateLevels()
        updateLyrics()
        hoverUpdate() // starts the close-when-idle timer even if it opened by click, menu or ⌥Space
    }

    // Hovering the notch opens the panel; it closes again when the pointer
    // leaves both, unless it was clicked (a click keeps it open).
    private var pointerInNotch = false, pointerInPanel = false, hoverOpened = false
    private var hoverTimer: Timer?
    private func hoverUpdate() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        var delay: TimeInterval = 0, action: (() -> Void)?
        if pointerInNotch && !panel.isExpanded && showing && !locked {
            delay = 0.15
            action = { [weak self] in
                guard let self, self.pointerInNotch, !self.panel.isExpanded else { return }
                self.refreshExtras()
                self.toastTimer?.invalidate()
                self.setPanel(.expanded)
                self.hoverOpened = true
            }
        } else if !pointerInNotch && !pointerInPanel && hoverOpened && panel.model.mode == .expanded && panel.model.tab == .none {
            delay = 0.6
            action = { [weak self] in
                guard let self, !self.pointerInNotch, !self.pointerInPanel, self.hoverOpened,
                      self.panel.model.mode == .expanded, self.panel.model.tab == .none else { return }
                // Hover events can be missed; trust where the pointer really is.
                if self.panel.pointerInside || self.hotspot.pointerInside { self.hoverUpdate(); return }
                self.collapsePanel()
            }
        } else if !pointerInNotch && !pointerInPanel && panel.isExpanded && !(selfTestOn && selfTestHold) && settings.autoClose {
            // Never open forever: once the pointer has been away for a while, it closes
            // (longer in Search, where you may be reading results).
            delay = panel.model.mode == .search ? 20 : 8
            action = { [weak self] in
                guard let self, !self.pointerInNotch, !self.pointerInPanel, self.panel.isExpanded else { return }
                if self.panel.pointerInside || self.hotspot.pointerInside { self.hoverUpdate(); return }
                self.collapsePanel()
            }
        }
        guard let action else { return }
        let t = Timer(timeInterval: delay, repeats: false) { _ in action() }
        RunLoop.main.add(t, forMode: .common)
        hoverTimer = t
    }

    private func togglePanel() {
        guard showing, !locked else { return }
        if hoverOpened && panel.model.mode == .expanded { hoverOpened = false; return } // click pins it open
        if panel.isExpanded {
            collapsePanel()
        } else {
            refreshExtras()
            toastTimer?.invalidate()
            setPanel(.expanded)
        }
    }

    /// The lock-screen scene on the desktop, until Esc or a click.
    private func showFullScreenLyrics() {
        guard let s = NSScreen.main ?? notchScreen else { return }
        collapsePanel()
        syncModels()
        let t0 = CACurrentMediaTime()
        lockCard.showFullScreen(on: s) { [weak self] in self?.lockCard.hideFullScreen() }
        let took = CACurrentMediaTime() - t0
        if took > 0.1 { Diag.log(String(format: "full-screen lyrics took %.0f ms to open", took * 1000)) }
    }

    /// ▶︎ with nothing playing: the player you used last (or the one you have), kept in the background.
    private func resumeLastPlayer() {
        let candidates = [settings.lastPlayer, nowPlaying.app, "Spotify", "Music"].compactMap { $0 }
        guard let app = candidates.first(where: { ($0 == "Music" || $0 == "Spotify") && Player.isInstalled($0) }) else {
            panel.model.flash = "Install Music or Spotify to play"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.panel.model.flash = nil }
            return
        }
        Diag.log("resume: \(app)")
        beginPlay(app == "Spotify" ? .spotify : .music) // anything an older pick starts late steps aside
        Player.resume(app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in self?.nowPlaying.refresh() }
    }

    /// ⌃⌥Space and the menu: open the player, or close it if it's open (even one opened by hovering).
    private func openOrClosePanel() {
        if panel.isExpanded { hoverOpened = false; collapsePanel() } else { togglePanel() }
    }

    private func collapsePanel() {
        setPanel(restingMode)
    }

    /// `gen`: the pick this command belongs to (PlayArbiter); nil for a command of its own.
    private func send(_ cmd: PlayerCommand, gen: Int? = nil) {
        NSLog("MR send \(cmd) to \(nowPlaying.app ?? "nil")")
        // Next with songs queued in the notch plays the queue, like Up Next in Music.
        if case .next = cmd, playNextQueued(reason: "next pressed") { return }
        if nowPlaying.app == "YouTube", browserFromApp {
            switch cmd {
            case .playPause, .pause, .next, .previous, .seek:
                YouTubePlayer.shared.send(cmd)
                return
            default: break
            }
        }
        if nowPlaying.app == "YouTube", browserFromSystem {
            switch cmd {
            case .playPause, .pause, .next, .previous, .seek:
                SystemNowPlaying.shared.send(cmd)
                return
            default: break
            }
        }
        switch cmd { // starting something in Music or Spotify: whatever else plays steps aside
        case .playTrack, .playPlaylist, .playPlaylistInOrder, .shufflePlaylist, .playInPlaylist, .playSpotify:
            if let gen, !arbiter.isCurrent(gen) { Diag.log("play: dropped \(cmd), a newer pick came first"); return }
            if YouTubePlayer.shared.isActive { YouTubePlayer.shared.stop() }
            if browserFromSystem, nowPlaying.isPlaying { SystemNowPlaying.shared.send(.pause) }
            let other: String
            if case .playSpotify = cmd { other = "Music" } else { other = "Spotify" }
            Player.send(.pause, app: other) // only if it's open; never launches it
        default: break
        }
        if case .playPause = cmd, nowPlaying.track == nil, !nowPlaying.isPlaying {
            resumeLastPlayer()
            return
        }
        var app = nowPlaying.app ?? "Music"
        var pick: (gen: Int, player: PlayArbiter.Player)?
        switch cmd { // library and playlist commands always belong to the Music app
        case .playTrack, .playPlaylist, .playPlaylistInOrder, .shufflePlaylist, .playInPlaylist: app = "Music"; pick = (0, .music)
        case .playSpotify: app = "Spotify"; pick = (0, .spotify)
        default: break
        }
        if let p = pick { pick = (gen ?? beginPlay(p.player), p.player); picksInFlight += 1 }
        Player.send(cmd, app: app) { [weak self] in
            if let pick, let self { self.picksInFlight -= 1; self.settlePlay(pick.gen, pick.player) } // a newer pick may have come meanwhile
            self?.nowPlaying.refresh()
            switch cmd {
            case .toggleShuffle, .cycleRepeat, .toggleLove, .setVolume: self?.refreshExtras()
            default: break
            }
        }
    }

    /// Results show in the notch for every source.
    private func search(_ q: String, _ source: PanelModel.Source) {
        let m = panel.model
        if source == .youtube { YouTubePlayer.shared.warm() } // ready before you pick
        m.searching = true
        Task { @MainActor [weak m] in
            var results: [SearchResult] = []
            switch source {
            case .music:
                // Your library first (plays instantly), then the whole Apple Music catalogue.
                let library = await withCheckedContinuation { c in Player.search(q) { c.resume(returning: $0) } }
                let catalog = await Player.catalog(q)
                let seen = Set(library.map { "\($0.title.lowercased())|\($0.artist.lowercased())" })
                results = Array(library.prefix(4)) + catalog.filter { !seen.contains("\($0.title.lowercased())|\($0.artist.lowercased())") }
            case .youtube where BrowserMusic.hasKey:
                results = await BrowserMusic.search(q)
                if let top = results.first { YouTubePlayer.shared.precue(top.id) }
            case .youtube:
                // No YouTube key: Apple's public search lists the songs here, and a
                // pick opens that song's YouTube search in your browser.
                results = await Player.catalog(q).map {
                    SearchResult(id: SavedSongs.lookupID(title: $0.title, artist: $0.artist), title: $0.title, artist: $0.artist,
                                 kind: .youtube, detail: $0.detail, art: $0.art, link: nil)
                }
            case .spotify:
                // Signed in to Spotify: its own search (songs play directly). Otherwise Apple's catalogue.
                results = SpotifyAPI.shared.isConnected ? await SpotifyAPI.shared.search(q) : []
                if results.isEmpty { results = await Player.catalog(q, kind: .spotify) }
            }
            guard let m else { return }
            guard m.query.trimmingCharacters(in: .whitespaces) == q else {
                if m.query.isEmpty { m.searching = false } // the notch closed meanwhile: no spinner left behind
                return
            }
            m.results = results
            m.searching = false
        }
    }

    /// ♥: the playing song into (or out of) the one Saved list, with whatever its
    /// app knows to play it again. Music's own ♥ follows along.
    private func toggleSaved() {
        guard let t = nowPlaying.track, !t.title.isEmpty else { return }
        let m = panel.model
        let finish = { [weak m] (id: String?, kind: SearchResult.Kind) in
            guard let m else { return }
            let r = SearchResult(id: id ?? SavedSongs.lookupID(title: t.title, artist: t.artist), title: t.title, artist: t.artist,
                                 kind: kind, detail: SavedSongs.detail(for: kind), art: t.artURL, link: nil)
            let now = SavedSongs.shared.toggle(r)
            m.saved = SavedSongs.shared.items
            m.currentSaved = now
            let note = now ? "Saved" : "Removed from Saved"
            m.flash = note
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if m.flash == note { m.flash = nil } }
            if let loved = m.extras?.loved, loved != now { m.extras?.loved = now; m.send(.toggleLove) }
        }
        switch nowPlaying.app {
        case "Music": Player.musicCurrentID { finish($0, .library) }
        case "Spotify": Player.spotifyCurrentURI { finish($0, .spotify) }
        default: finish(browserFromApp ? YouTubePlayer.shared.videoID : nil, .youtube) // a browser tab: found by name later
        }
    }

    private func updateSavedMark() {
        let on = nowPlaying.track.map { SavedSongs.shared.contains(title: $0.title, artist: $0.artist) } ?? false
        if panel.model.currentSaved != on { panel.model.currentSaved = on }
    }

    private func playResult(_ r: SearchResult) {
        // A saved song without an ID from its app: find it again by name first.
        if SavedSongs.needsLookup(r) {
            switch r.kind {
            case .youtube where !BrowserMusic.hasKey:
                BrowserMusic.openSearch("\(r.title) \(r.artist)")
                return
            case .youtube:
                Task { @MainActor [weak self] in
                    if let hit = await BrowserMusic.search("\(r.title) \(r.artist)").first { self?.playResult(hit) }
                    else { self?.status("Couldn't find “\(r.title)” on YouTube") }
                }
                return
            case .library, .appleMusic:
                Player.search("\(r.title) \(r.artist)") { [weak self] found in
                    if let hit = found.first { self?.playResult(hit) } else { self?.status("“\(r.title)” isn't in your library") }
                }
                return
            case .spotify:
                break // Spotify finds it by name below
            }
        }
        Player.lastCommandAt = Date()
        let background = NSWorkspace.OpenConfiguration()
        background.activates = false
        // This pick is now the one that plays; anything an older pick starts late steps aside.
        let gen = beginPlay(r.kind == .youtube ? .youtube : r.kind == .spotify ? .spotify : .music)
        switch r.kind {
        case .library:
            send(.playTrack(r.id), gen: gen)
        case .appleMusic:
            if YouTubePlayer.shared.isActive { YouTubePlayer.shared.stop() }
            playCatalogSong(r, gen: gen)
        case .youtube:
            playYouTubeHere(r, gen: gen)
        case .spotify where r.id.hasPrefix("spotify:track:"):
            send(.playSpotify(r.id, r.link?.absoluteString), gen: gen)
        case .spotify where SpotifyAPI.shared.isConnected:
            Task { @MainActor [weak self] in // find it on Spotify, then play it there directly
                if let uri = await SpotifyAPI.shared.uri(for: r.title, artist: r.artist) {
                    self?.send(.playSpotify(uri, nil), gen: gen) // (dropped if a newer pick came meanwhile)
                } else {
                    self?.status("“\(r.title)” isn't on Spotify")
                }
            }
        case .spotify:
            let term = "\(r.title) \(r.artist)".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            if let url = URL(string: "spotify:search:" + term) { NSWorkspace.shared.open(url, configuration: background) }
        }
    }

    /// Which kind of result fits the app that's playing (suggestions and charts follow it).
    private var currentKind: SearchResult.Kind {
        switch nowPlaying.app {
        case "Spotify": return .spotify
        case "Music", "Apple Music", nil: return .appleMusic
        default: return .youtube // a browser
        }
    }

    private func loadSuggestions() {
        let m = panel.model
        guard let track = nowPlaying.track else { m.suggestions = []; return }
        let kind = currentKind
        let vid = browserFromApp ? YouTubePlayer.shared.videoID : nil
        m.listsLoading = true
        m.suggestions = []
        Task { @MainActor [weak m] in
            let list = await Player.suggestions(after: track, kind: kind, videoID: vid)
            m?.suggestions = Array(list.prefix(20))
            m?.listsLoading = false
        }
    }

    /// Charts for one app.
    private func loadChartList(_ src: PanelModel.Source) {
        panel.model.chartList = Charts.basic(for: src)
    }

    private func openChart(_ c: ChartRef) {
        let m = panel.model
        switch c.ref {
        case .spotifyPlaylist: // Spotify's own playlists open in the Spotify app
            if let link = c.link {
                let background = NSWorkspace.OpenConfiguration()
                background.activates = false
                NSWorkspace.shared.open(link, configuration: background)
                status("“\(c.name)” opened in Spotify")
            }
            return
        case let .youtubeSearch(q) where !BrowserMusic.hasKey:
            BrowserMusic.openSearch(q)
            return
        default: break
        }
        m.openChart = c
        m.charts = []
        m.listsLoading = true
        Task { @MainActor [weak m] in
            let songs = await Charts.songs(c)
            guard let m, m.openChart == c else { return }
            m.charts = songs
            m.listsLoading = false
            if songs.isEmpty { Diag.log("chart \(c.name): no songs") }
        }
    }

    /// The notch's queue: when a song ends, the next queued one plays,
    /// whichever app it belongs to. `QueueHandoff` decides when (see its tests);
    /// it starts the queued song just before the end, so the app's own next
    /// song or Autoplay suggestion never gets in first.
    private var handoff = QueueHandoff()
    private var queueTimer: Timer?
    private var resyncedNearEnd: String?
    private var queueWatch: AnyCancellable?
    private var lastQueueReason = "" // what last played the queue (the self-test checks it)
    /// The last reading with a song in it, and when: to notice a skip made outside the notch.
    private var lastSongReading: (r: QueueHandoff.Reading, at: Date)?

    private var queueReading: QueueHandoff.Reading {
        let t = nowPlaying.track
        return .init(key: t.map { "\($0.app)|\($0.title)|\($0.artist)" }, playing: nowPlaying.isPlaying,
                     position: nowPlaying.currentTime, duration: t?.duration ?? 0, age: nowPlaying.readingAge)
    }

    private func advanceQueueIfNeeded() {
        let r = queueReading
        let queued = !panel.model.queue.isEmpty
        // Entering the last seconds: read the exact playhead once (a seek in the app isn't broadcast).
        if handoff.wantsNearEndRefresh(r, queued: queued, alreadyFor: resyncedNearEnd) {
            resyncedNearEnd = r.key
            nowPlaying.refresh()
        }
        // The song before, with its playhead carried forward to now.
        let prev = lastSongReading.map { last -> QueueHandoff.Reading in
            var p = last.r
            if p.playing { p.position += Date().timeIntervalSince(last.at) }
            return p
        }
        if r.key != nil { lastSongReading = (r, Date()) }
        if handoff.update(r, queued: queued) {
            playNextQueued(reason: "song ended")
        } else if queued, let prev, let app = nowPlaying.track?.app, app == "Music" || app == "Spotify",
                  handoff.isUserSkip(previous: prev, now: r, playerFrontmost: Self.isFrontmost(app),
                                     secondsSinceOurCommand: Date().timeIntervalSince(Player.lastCommandAt)) {
            // Next pressed on AirPods, Control Center, headphones or Siri: the player has
            // already moved on to its own pick, so the queue's head replaces it.
            playNextQueued(reason: "skipped in \(app)")
        }
        updateQueueTimer()
    }

    static func isFrontmost(_ app: String) -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == (app == "Music" ? "com.apple.Music" : "com.spotify.client")
    }

    /// Plays the head of the queue now. False when the queue is empty.
    @discardableResult
    private func playNextQueued(reason: String) -> Bool {
        let m = panel.model
        guard !m.queue.isEmpty else { return false }
        let next = m.queue.removeFirst()
        lastQueueReason = reason
        Diag.log("queue: playing next \(next.title) (\(reason))")
        handoff.started(title: next.title)
        playResult(next)
        prepareQueue()
        updateQueueTimer()
        return true
    }

    /// Checks the playhead only while something is queued: every few seconds,
    /// then several times a second in a song's last seconds.
    private func updateQueueTimer() {
        queueTimer?.invalidate()
        queueTimer = nil
        nowPlaying.watchingQueue = !panel.model.queue.isEmpty
        guard !panel.model.queue.isEmpty else { return }
        let t = Timer(timeInterval: QueueHandoff.nextCheck(queueReading), repeats: false) { [weak self] _ in
            self?.advanceQueueIfNeeded()
        }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        queueTimer = t
    }

    /// Catalogue songs waiting in the queue are looked up in your library ahead
    /// of time, so they start the moment the song before ends.
    private enum ReadySong { case library(String), notchSearch(String) }
    private var readySongs: [String: ReadySong] = [:]
    private var preparing: Set<String> = []
    private func prepareQueue() {
        for r in panel.model.queue.prefix(2) where r.kind == .appleMusic { prepare(r) }
    }
    private func prepare(_ r: SearchResult) {
        guard readySongs[r.id] == nil, preparing.insert(r.id).inserted else { return }
        Player.libraryMatch(title: r.title, artist: r.artist) { [weak self] id in
            guard let self else { return }
            if let id { self.readySongs[r.id] = .library(id); self.preparing.remove(r.id); return }
            Player.notchSearchTrack(title: r.title) { [weak self] id in
                if let id { self?.readySongs[r.id] = .notchSearch(id) }
                self?.preparing.remove(r.id)
            }
        }
    }

    /// Catalogue songs play in the Music app: one you already have (or saved
    /// earlier to "Notch Searches") plays at once; anything else opens in Music,
    /// through Apple's own link, for you to play or add there.
    private var catalogJob = 0
    private var catalogGen = 0 // the pick the current catalogue job belongs to
    /// Still the catalogue song to play: no newer catalogue job, and no newer pick of any kind.
    private func catalogCurrent(_ job: Int) -> Bool { job == catalogJob && arbiter.isCurrent(catalogGen) }

    /// Only the newest pick plays (see PlayArbiter).
    private var arbiter = PlayArbiter()
    @discardableResult private func beginPlay(_ p: PlayArbiter.Player) -> Int { arbiter.request(p) }
    private var picksInFlight = 0 // Music/Spotify commands of picks still waiting to run
    private var lateLandedAt = Date.distantPast
    /// Music or Spotify starting now may be an older pick landing late (it's being paused):
    /// then it mustn't close the newer YouTube pick.
    private var musicStartMayBeLate: Bool {
        arbiter.target == .youtube && (picksInFlight > 0 || Date().timeIntervalSince(lateLandedAt) < 5)
    }
    /// A pick's player has started: stop the players that shouldn't be playing now.
    private func settlePlay(_ gen: Int, _ started: PlayArbiter.Player) {
        let stop = arbiter.toStop(afterStarting: started, gen: gen)
        if !arbiter.isCurrent(gen), stop.contains(started) {
            Diag.log("play: an older \(started.rawValue) pick landed late; pausing it")
            lateLandedAt = Date()
        }
        for p in stop {
            switch p {
            case .youtube: if YouTubePlayer.shared.isActive { YouTubePlayer.shared.stop() }
            case .music, .spotify: Player.send(.pause, app: p.rawValue) // only if it's open; never launches it
            }
        }
    }
    private func playCatalogSong(_ r: SearchResult, gen: Int) {
        catalogJob += 1
        catalogGen = gen
        switch readySongs[r.id] { // looked up while it waited in the queue
        case let .library(id)?: send(.playTrack(id), gen: gen); return
        case let .notchSearch(id)?: send(.playInPlaylist(Player.notchSearchesName, id), gen: gen); return
        case nil: break
        }
        let job = catalogJob
        Player.libraryMatch(title: r.title, artist: r.artist) { [weak self] id in
            guard let self, self.catalogCurrent(job) else { return }
            if let id { self.send(.playTrack(id), gen: gen); return }
            Player.notchSearchTrack(title: r.title) { [weak self] id in
                guard let self, self.catalogCurrent(job) else { return }
                if let id { self.send(.playInPlaylist(Player.notchSearchesName, id), gen: gen); return }
                self.openInMusic(r)
            }
        }
    }

    /// A short status line in the open player (a pick from Search closes the search bar).
    private func status(_ text: String?) {
        let m = panel.model
        m.notice = text // shown under the search bar while it's open (e.g. picking from a chart)
        m.flash = text  // shown in the player
        guard text != nil else { return }
        // After the current event: a pick from the search list closes the bar right after this.
        DispatchQueue.main.async { [weak self] in
            guard let self, m.flash == text, self.panel.model.mode != .search, !self.panel.isExpanded,
                  self.showing, !self.locked else { return }
            self.setPanel(.expanded)
        }
    }

    /// Not in your library: open the song's Apple Music page in the Music app
    /// (in the background where macOS allows), to play or add it there.
    private func openInMusic(_ r: SearchResult) {
        let link = r.link ?? URL(string: "music://music.apple.com/song/\(r.id)")
        guard let link else { return }
        let background = NSWorkspace.OpenConfiguration()
        background.activates = false
        NSWorkspace.shared.open(link, configuration: background)
        status("“\(r.title)” opened in Music")
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.panel.model.flash?.hasPrefix("“\(r.title)”") == true { self?.status(nil) }
        }
    }

    private func refreshExtras() {
        let app = nowPlaying.app ?? "Music"
        Player.extras(app: app) { [weak self] e in
            guard let self else { return }
            for m in [self.panel.model, self.lockCard.model] {
                if m.extras != e { m.extras = e }
                if let e { m.volume = Double(e.volume) / 100 }
            }
        }
    }

    private func showToast() {
        guard settings.peek, showing, !locked, nowPlaying.isPlaying, !panel.isExpanded, panel.model.hasNotch else { return }
        setPanel(.toast)
        toastTimer?.invalidate()
        let t = Timer(timeInterval: 2.6, repeats: false) { [weak self] _ in
            guard let self, self.panel.model.mode == .toast else { return }
            self.setPanel(self.restingMode)
        }
        RunLoop.main.add(t, forMode: .common)
        toastTimer = t
    }

    /// Two-finger scroll on the notch changes the player's volume.
    private var lastScrollAt = Date.distantPast
    private func scrollVolume(_ dy: CGFloat) {
        guard let app = nowPlaying.app, app != "YouTube" else { return }
        let m = panel.model
        // A new scroll starts from the player's real volume, never a remembered one (the
        // volume may have changed in the player, or for a call, since it was last read).
        if m.extras == nil || Date().timeIntervalSince(lastScrollAt) > 1.5 { refreshExtras() }
        lastScrollAt = Date()
        m.volume = min(1, max(0, m.volume + Double(dy) * 0.006))
        if !panel.isExpanded && panel.model.hasNotch && panel.model.mode != .volume { setPanel(.volume) }
        if volumeSend == nil {
            let t = Timer(timeInterval: 0.12, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.volumeSend = nil
                Player.send(.setVolume(Int((self.panel.model.volume * 100).rounded())), app: app)
            }
            RunLoop.main.add(t, forMode: .common)
            volumeSend = t
        }
        volumeTimer?.invalidate()
        let hide = Timer(timeInterval: 1.2, repeats: false) { [weak self] _ in
            guard let self, self.panel.model.mode == .volume else { return }
            self.setPanel(self.restingMode)
        }
        RunLoop.main.add(hide, forMode: .common)
        volumeTimer = hide
    }

    /// Feeds the island's level meter from the analyser, at most 20 times a
    /// second, and only while it is on screen and music plays.
    private func updateLevels() {
        let visible = [.island, .toast, .expanded].contains(panel.model.mode)
        let want = visible && nowPlaying.isPlaying && (tap.isRunning || Demo.isOn) && showing && !probeOff.contains("meter")
        // The closed notch's meter is tiny: 12 updates a second there (each one re-lays out
        // the notch's SwiftUI view); 20 while the player is open.
        let rate: Double = lowPower ? 10 : (panel.model.mode == .expanded ? 20 : 12)
        if want, let t = levelTimer, abs(t.timeInterval - 1 / rate) > 0.001 { stopLevels() }
        if want, levelTimer == nil {
            let t = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in self?.pushLevels() }
            t.tolerance = 0.02
            RunLoop.main.add(t, forMode: .common)
            levelTimer = t
        } else if !want {
            stopLevels()
            let rest: [CGFloat] = nowPlaying.isPlaying ? [0.45, 0.7, 0.55, 0.35] : [0.25, 0.25, 0.25, 0.25]
            panel.model.meter.set(rest)
        }
    }

    private func stopLevels() {
        levelTimer?.invalidate()
        levelTimer = nil
    }

    private func pushLevels() {
        let f = Demo.isOn ? Demo.features(at: CACurrentMediaTime()) : tap.analyzer.snapshot()
        let raw = f.silent ? [0, 0, 0, 0] : [f.bass, f.level, f.mid, f.high * 1.3]
        let next = raw.map { CGFloat(0.18 + 0.82 * min(1, max(0, $0))) }
        let cur = panel.model.levels
        if zip(cur, next).contains(where: { abs($0 - $1) > 0.03 }) { panel.model.meter.set(next) }
    }

    // MARK: Shared model for the panel and lock card

    private func syncModels() {
        let t = nowPlaying.track
        let colors = settings.theme.colors.map { Color(nsColor: $0) }
        for m in [panel.model, lockCard.model] {
            func set<V: Equatable>(_ kp: ReferenceWritableKeyPath<PanelModel, V>, _ v: V) {
                if m[keyPath: kp] != v { m[keyPath: kp] = v }
            }
            set(\.title, t?.title ?? "")
            set(\.artist, t?.artist ?? "")
            set(\.app, nowPlaying.app ?? "Music")
            set(\.isPlaying, nowPlaying.isPlaying)
            set(\.duration, t?.duration ?? 0)
            set(\.colors, colors)
            set(\.lines, lines)
            // Only a real change moves the playhead: re-stating the same time would
            // redraw the panel and nudge the scrubber back and forth.
            let now = Date(), pos = nowPlaying.currentTime + lyricOffset
            if abs(m.time(at: now) - pos) > 0.25 || !m.isPlaying && m.position != pos {
                m.position = pos
                m.positionAt = now
            }
            if m.artwork !== artwork { m.artwork = artwork }
        }
    }

    /// Demo only: keep a lock-screen look on the desktop for previewing.
    private var demoLockPreview: LockStyle?

    private func updateLockCard() {
        if let style = demoLockPreview, let s = notchScreen ?? NSScreen.main {
            lockCard.show(on: s, style: style, lockScreen: false)
            return
        }
        if onLockScreen && nowPlaying.track != nil && !asleep, let s = notchScreen ?? NSScreen.main {
            lockCard.show(on: s, style: settings.lockStyle)
        } else {
            lockCard.hide()
        }
        // While music plays on the lock screen, keep the display on so the scene stays
        // (macOS otherwise blanks a locked screen within seconds). Paused: normal sleep.
        keepDisplayOn(onLockScreen && settings.lockStyle != .off && settings.keepScreenOn && nowPlaying.isPlaying && nowPlaying.track != nil)
    }

    private var displayAssertion: IOPMAssertionID = 0
    private func keepDisplayOn(_ on: Bool) {
        if on, displayAssertion == 0 {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Showing the album and lyrics on the lock screen" as CFString, &id) == kIOReturnSuccess {
                displayAssertion = id
                Diag.log("lock screen: keeping the display on while music plays")
            }
        } else if !on, displayAssertion != 0 {
            IOPMAssertionRelease(displayAssertion)
            displayAssertion = 0
        }
    }

    // MARK: Now playing + lyrics

    // MARK: Meaning of lyrics in another language

    private var meaningLanguage: Locale.Language?
    private var meaningTrack: Track?

    private func prepareMeaning(for track: Track) {
        let m = panel.model
        m.meanings = []
        m.meaningNote = nil
        meaningTrack = track
        let original = Lyrics.originalLines(for: track) ?? lines.map(\.text)
        meaningLanguage = original.count == lines.count ? Meaning.language(of: original) : nil
        m.canShowMeaning = meaningLanguage != nil
        if m.showMeaning { loadMeaning() }
    }

    private func loadMeaning() {
        let m = panel.model
        guard let lang = meaningLanguage, let track = meaningTrack, m.meanings.isEmpty else { return }
        let original = Lyrics.originalLines(for: track) ?? lines.map(\.text)
        m.meaningNote = "Translating…"
        Task { @MainActor [weak self, weak m] in
            let result = await Meaning.translate(original, from: lang)
            guard let self, let m, Self.sameSong(self.meaningTrack, track) else { return }
            switch result {
            case let .lines(out): m.meanings = out; m.meaningNote = nil
            case let .needsDownload(name):
                m.meaningNote = "Download \(name) once: System Settings › General › Language & Region › Translation Languages"
            case let .unavailable(why): m.meaningNote = why
            }
        }
    }

    /// Asks for your Spotify app's Client ID once, then signs in on Spotify's own page.
    private func connectSpotify() {
        if SpotifyAPI.builtInClientID != nil { SpotifyAPI.shared.connect(); return }
        let alert = NSAlert()
        alert.messageText = "Connect Spotify"
        alert.informativeText = """
        1. Open developer.spotify.com › Dashboard › Create app (free).
        2. Redirect URI: \(SpotifyAPI.redirect)  ·  API: Web API.
        3. Copy the app's Client ID here. You'll then sign in on Spotify's page.
        """
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 300, height: 24))
        field.placeholderString = "Client ID"
        field.stringValue = SpotifyAPI.shared.clientID ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Sign in")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let id = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        SpotifyAPI.shared.clientID = id
        SpotifyAPI.shared.connect()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "cantica" { SpotifyAPI.shared.handle(url) }
    }

    private var searchShortcut: Bool { settings.searchShortcut }

    private func searchFromAnywhere() {
        guard showing, !locked else { return }
        if panel.model.mode == .search { collapsePanel() } else { panel.model.enterSearch() }
    }

    // MARK: Smart quiet (calls)

    /// When the microphone is in use (a call, a voice note): the notch hides its
    /// island, lyrics strip and glow, and the music drops to a quarter. Both
    /// come back when the microphone is free. The player can still be opened.
    private var quietDuringCalls: Bool { settings.quietDuringCalls }
    private var inCall = false
    /// Volumes turned down for a call, kept (and saved) until really put back.
    private var duck = CallDuck(saved: UserDefaults.standard.dictionary(forKey: "callDuck"))
    private var restoringDuck: Set<String> = []
    private func saveDuck() { UserDefaults.standard.set(duck.saved, forKey: "callDuck") }
    /// Puts back what a call turned down: when the call ends, or later (after a quit,
    /// or once the player is open again) if it couldn't be done then.
    private func restoreDuck() {
        guard !inCall else { return }
        for (app, volume) in duck.toRestore where Player.isRunning(app) && restoringDuck.insert(app).inserted {
            Diag.log("call over: \(app) volume back to \(volume)")
            Player.send(.setVolume(volume), app: app) { [weak self] in
                guard let self else { return }
                self.restoringDuck.remove(app)
                guard !self.inCall else { return } // a new call meanwhile keeps the original
                self.duck.restored(app: app)
                self.saveDuck()
                self.refreshExtras()
            }
        }
    }

    private func callChanged(_ micOn: Bool) {
        let want = micOn && quietDuringCalls
        guard want != inCall else { return }
        inCall = want
        if want {
            if let app = nowPlaying.app, nowPlaying.isPlaying, app == "Music" || app == "Spotify" {
                Player.extras(app: app) { [weak self] e in
                    guard let self, self.inCall, let e else { return }
                    let level = self.duck.callStarted(app: app, volume: e.volume)
                    self.saveDuck()
                    Player.send(.setVolume(level), app: app)
                }
            }
            YouTubePlayer.shared.setVolume(0.25)
        } else {
            restoreDuck()
            YouTubePlayer.shared.setVolume(1)
        }
        rebuildOverlays()
        updateLyrics()
    }

    private var lastPlayingLog = ""
    private var lyricsGap: DispatchWorkItem?
    private var lyricsGapOver = false
    static func sameSong(_ a: Track?, _ b: Track?) -> Bool {
        guard let a, let b, !a.title.isEmpty else { return false }
        return a.title.lowercased() == b.title.lowercased() && a.artist.lowercased() == b.artist.lowercased()
    }

    /// Anything macOS reports playing outside Music / Spotify (any browser, Zen included).
    private var browserFromSystem = false
    /// Needs no setting or permission: YouTube (signed in, Premium) in any browser just shows up.
    private func systemNowPlayingChanged(_ st: SystemNowPlaying.State?) {
        // The in-app YouTube player wins while it plays (and its own audio shows up here too).
        if YouTubePlayer.shared.isPlaying { return }
        if let st, st.bundle == Bundle.main.bundleIdentifier || st.bundle.contains("WebKit") { return }
        if let st, !st.isNative {
            // A scriptable browser's own reading is more exact; keep it while it plays.
            if nowPlaying.app == "YouTube", !browserFromSystem, nowPlaying.browser?.playing == true { return }
            browserFromSystem = true
            var t = BrowserMusic.parse(title: st.title, url: "")
            if t.artist.isEmpty { t.artist = st.artist.replacingOccurrences(of: "VEVO", with: "").replacingOccurrences(of: " - Topic", with: "") }
            t.duration = st.duration
            t.artURL = st.artURL
            nowPlaying.setBrowser(.init(track: t, playing: st.playing, position: st.position, duration: st.duration > 0 ? st.duration : nil))
        } else if browserFromSystem {
            browserFromSystem = false
            nowPlaying.setBrowser(nil)
        }
    }

    /// YouTube playing inside the app (picked from the notch).
    private var browserFromApp = false
    private func inAppYouTubeChanged(_ st: BrowserMusic.State?) {
        panel.model.canOpenInYouTube = st != nil
        if let st {
            let starting = !browserFromApp
            browserFromApp = true
            browserFromSystem = false
            nowPlaying.setBrowser(st, force: starting) // only at the pick; after that Music/Spotify playing wins
        } else if browserFromApp {
            browserFromApp = false
            nowPlaying.setBrowser(nil)
        }

    }

    /// A YouTube song played here has ended: the queue first, else a similar song.
    private func inAppYouTubeEnded(_ track: Track) {
        let m = panel.model
        // Only carry on if YouTube is still what the notch is playing.
        guard nowPlaying.app == "YouTube", browserFromApp else { return }
        if handoff.ended(key: "\(track.app)|\(track.title)|\(track.artist)", queued: !m.queue.isEmpty) {
            playNextQueued(reason: "YouTube song ended")
            return
        }
        if !m.queue.isEmpty { return } // already moving on to the queued song
        // YouTube's own autoplay usually carries on; step in only if it doesn't.
        let ended = YouTubePlayer.shared.videoID
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, YouTubePlayer.shared.videoID == ended, !YouTubePlayer.shared.isPlaying, YouTubePlayer.shared.isActive,
                  self.browserFromApp, !(self.nowPlaying.isPlaying && self.nowPlaying.app != "YouTube") else { return }
            self.playSimilar(to: track)
        }
    }

    private func playSimilar(to track: Track) {
        Task { @MainActor [weak self] in
            let found = await Player.suggestions(after: track, kind: .youtube, videoID: YouTubePlayer.shared.videoID)
            guard let self, let next = found.first(where: { $0.id != YouTubePlayer.shared.videoID }) else { return }
            Diag.log("youtube in app: autoplay \(next.title)")
            self.playResult(next)
        }
    }

    // MARK: Save to playlist

    private func loadSaveTargets() {
        let m = panel.model
        m.saveTargets = []
        m.saveNote = nil
        m.saveNeedsSignIn = false
        switch nowPlaying.app {
        case "Music":
            m.saveNote = "Loading your playlists…"
            Player.editablePlaylists { [weak m] names in
                m?.saveTargets = names.map { .init(id: $0, name: $0) }
                m?.saveNote = names.isEmpty ? "No playlists yet: make one below" : nil
            }
        case "YouTube":
            m.saveNote = "Open it in YouTube (↗) to save it to a playlist there"
        case "Spotify" where SpotifyAPI.shared.isConnected:
            m.saveNote = "Loading your Spotify playlists…"
            Task { @MainActor [weak m] in
                let lists = await SpotifyAPI.shared.myPlaylists()
                m?.saveTargets = lists.map { .init(id: $0.id, name: $0.name) }
                m?.saveNote = lists.isEmpty ? "Couldn't load your Spotify playlists" : nil
            }
        case "Spotify":
            m.saveNote = "Connect Spotify (menu › More › Connect Spotify) to save to your playlists. The ♥ works."
        default:
            m.saveNote = "Nothing playing"
        }
    }

    private func save(to t: PanelModel.SaveTarget, create: Bool) {
        let m = panel.model
        let done = { [weak m] (ok: Bool) in
            guard let m else { return }
            m.flash = ok ? "Saved to \(t.name)" : "Couldn't save to \(t.name)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { if m.flash?.hasSuffix(t.name) == true { m.flash = nil } }
            if ok { m.tab = .none }
        }
        if nowPlaying.app == "Music" {
            Player.addCurrentTrack(to: t.name, create: create) { done($0) }
        } else if nowPlaying.app == "Spotify" {
            Player.spotifyCurrentURI { uri in
                guard let uri else { done(false); return }
                Task { @MainActor in
                    done(create ? await SpotifyAPI.shared.newPlaylist(t.name, with: uri) : await SpotifyAPI.shared.add(uri, toPlaylist: t.id))
                }
            }
        }
    }

    /// One thing plays at a time: stop Music / Spotify / a browser tab before YouTube starts here.
    private func playYouTubeHere(_ r: SearchResult, gen: Int? = nil) {
        let gen = gen ?? beginPlay(.youtube)
        if nowPlaying.isPlaying, let app = nowPlaying.app, app == "Music" || app == "Spotify" {
            Player.send(.pause, app: app)
        } else if nowPlaying.isPlaying, browserFromSystem {
            SystemNowPlaying.shared.send(.pause)
        }
        browserFromSystem = false
        let secs = r.detail.split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
        YouTubePlayer.shared.play(videoID: r.id, title: r.title, artist: r.artist, duration: secs)
        settlePlay(gen, .youtube) // Music or Spotify pause even if a command of theirs is still on its way
    }

    /// A YouTube-poll result, without wiping what the system reader found.
    private func setPolledBrowser(_ state: BrowserMusic.State?) {
        if YouTubePlayer.shared.isPlaying || (state == nil && (browserFromSystem || browserFromApp)) { return }
        browserFromApp = false
        if state != nil { browserFromSystem = false }
        nowPlaying.setBrowser(state)
    }
    private func nowPlayingChanged() {
        advanceQueueIfNeeded()
        updateSavedMark()
        if !duck.toRestore.isEmpty, !inCall, let a = nowPlaying.app, duck.toRestore[a] != nil { restoreDuck() } // open again
        let track = nowPlaying.track
        let state = "\(nowPlaying.app ?? "none") playing=\(nowPlaying.isPlaying) track=\(track?.title ?? "none")"
        if state != lastPlayingLog { lastPlayingLog = state; Diag.log("now playing: \(state)") }
        if let a = nowPlaying.app, a == "Music" || a == "Spotify", nowPlaying.isPlaying { settings.lastPlayer = a }
        // Music or Spotify started (in their app, a media key, or the notch): YouTube here
        // hands over completely, so its autoplay can't come back over them.
        if nowPlaying.isPlaying, nowPlaying.app == "Music" || nowPlaying.app == "Spotify", YouTubePlayer.shared.isActive,
           Date().timeIntervalSince(YouTubePlayer.shared.startedAt) > 3, !musicStartMayBeLate {
            Diag.log("\(nowPlaying.app!) started: closing YouTube in the notch")
            YouTubePlayer.shared.stop()
        }
        // Only a different song resets the lyrics. Small changes (duration,
        // artwork, which reader answered) used to clear them every few seconds.
        if let track, Self.sameSong(track, lyricsTrack) {
            lyricsGap?.cancel(); lyricsGap = nil
            lyricsTrack = track
        } else if track == nil, lyricsTrack != nil, !lyricsGapOver {
            // A reading can briefly come back empty; wait before dropping the lyrics.
            if lyricsGap == nil {
                let w = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lyricsGap = nil
                    if self.nowPlaying.track == nil { self.lyricsGapOver = true; self.nowPlayingChanged(); self.lyricsGapOver = false }
                }
                lyricsGap = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
            }
        } else if track != lyricsTrack {
            lyricsGap?.cancel(); lyricsGap = nil
            let changedSong = track != nil && (track?.title != lyricsTrack?.title || track?.artist != lyricsTrack?.artist)
            Diag.log("lyrics: new song \(track?.title ?? "none")")
            lyricsTrack = track
            lines = []
            panel.model.canShowMeaning = false
            panel.model.meanings = []
            lyricOffset = 0
            island.show(line: nil, litIndex: -1)
            if let track {
                do {
                    lyricsState = "Looking for lyrics…"
                    Task { @MainActor [weak self] in
                        let found = await Lyrics.fetch(for: track)
                        guard let self, Self.sameSong(self.lyricsTrack, track) else { return }
                        self.lines = found
                        self.lyricsState = found.isEmpty ? "No synced lyrics" : "Lyrics synced"
                        self.prepareMeaning(for: track)
                        self.syncModels()
                        self.updateLyrics()
                    }
                }
                if changedSong {
                    Player.artwork(for: track) { [weak self] img in
                        guard let self, self.lyricsTrack?.title == track.title, self.lyricsTrack?.artist == track.artist else { return }
                        self.artworkArrived(img)
                    }
                    refreshExtras()
                    showToast()
                }
            } else {
                lyricsState = "—"
                artwork = nil
            }
        }
        statusItem.button?.appearsDisabled = !(nowPlaying.isPlaying || cantTellWhatsPlaying)
        syncModels()
        ensureTap()
        updateActivity()
        updateLockCard()
        if [.hidden, .island].contains(panel.model.mode) { setPanel(restingMode) } else { updateLevels() }
        wake()
        updateLyrics()
        if !nowPlaying.isPlaying || nowPlaying.app == "YouTube" { startYouTubeWatch() }
    }

    /// New cover: use it everywhere, and let it colour the light.
    private func artworkArrived(_ img: NSImage?) {
        artwork = img
        Theme.albumColors = img.flatMap(Palette.colors(from:)) ?? (img != nil ? Theme.moonlight.colors : nil)
        if settings.theme == .album && showing {
            glow.rebuild(style: settings.edge, theme: .album, lockScreen: onLockScreen)
            glow.apply(halo: halo, core: core)
            island.setTheme(.album)
        }
        syncModels()
    }

    /// Event-driven: shows the right word, then sleeps until the next word.
    private func updateLyrics() {
        lyricTimer?.invalidate()
        lyricTimer = nil
        let playingLyrics = nowPlaying.isPlaying && !lines.isEmpty && showing && !probeOff.contains("lyrics")
        let stripOK = settings.lyrics != .off && !locked && !panel.coversBelowNotch && !inCall
        let cardOK = lockCard.model.title.isEmpty == false && onLockScreen
        let panelOK = panel.isExpanded
        nowPlaying.precise = playingLyrics && (stripOK || cardOK || panelOK)
        guard playingLyrics else {
            island.setVisibleIfNeeded(false)
            setLyric(nil, index: nil, lit: -1)
            return
        }

        let t = nowPlaying.currentTime + lyricOffset
        var next: Double
        if let i = Lyrics.lineIndex(lines, at: t) {
            let line = lines[i]
            let lit = line.words.lastIndex { $0.time <= t } ?? -1
            if stripOK {
                island.show(line: line, litIndex: lit)
                island.setVisibleIfNeeded(true)
            } else {
                island.setVisibleIfNeeded(false)
            }
            setLyric(line, index: i, lit: lit)
            next = lit + 1 < line.words.count ? line.words[lit + 1].time : line.end + 0.41
            if i + 1 < lines.count { next = min(next, lines[i + 1].time) }
        } else {
            island.setVisibleIfNeeded(false)
            setLyric(nil, index: nil, lit: -1)
            next = lines.first { $0.time > t }?.time ?? t + 5
        }
        guard stripOK || cardOK || panelOK else { return } // nothing showing lyrics: no timer
        let delay = max(0.03, min(5, next - t + 0.01))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.updateLyrics() }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        lyricTimer = timer
    }

    private func setLyric(_ line: LyricLine?, index: Int?, lit: Int) {
        for m in [panel.model, lockCard.model] where m.lineIndex != index { m.lineIndex = index }
        // The word-by-word highlight is drawn only by the lock card; changing it on
        // the panel's model would redraw the whole open panel on every word.
        if lockCard.model.lit != lit { lockCard.model.lit = lit }
    }

    /// Demo mode only: lets a script drive the UI for testing and screenshots.
    private func demoCommand(_ c: String) {
        switch c {
        case "open": if !panel.isExpanded { togglePanel() }
        case "close": collapsePanel()
        case "tab:lyrics": panel.model.tab = .lyrics
        case "tab:search": panel.model.tab = .search
        case "tab:playlists":
            panel.model.playlists = ["Late Night Drive", "Focus", "Sunday Morning", "Gym"]
            panel.model.tab = .playlists
        case "tab:none": panel.model.tab = .none
        case "next": send(.next)
        case "prev": send(.previous)
        case "pause": send(.playPause)
        case "toast": showToast()
        case "volume": scrollVolume(30)
        case "lockcard": lockCard.hide(); demoLockPreview = .card; updateLockCard()
        case "lockscene": lockCard.hide(); demoLockPreview = .scene; updateLockCard()
        case "lockcard-off": demoLockPreview = nil; lockCard.hide()
        case "nolyrics": lines = []; syncModels(); updateLyrics()
        case "fullscreen": showFullScreenLyrics()
        case let c where c.hasPrefix("searchbar:"):
            panel.model.enterSearch()
            panel.model.query = String(c.dropFirst("searchbar:".count))
        case "share":
            let m = panel.model
            MainActor.assumeIsolated { _ = ShareCard.make(cover: m.artwork, line: m.currentLine ?? m.lines.first, title: m.title, artist: m.artist) }
        case "fullscreen-off": lockCard.hideFullScreen()
        case let c where c.hasPrefix("search:"): // search:youtube:query
            let parts = c.split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { return }
            panel.model.tab = .search
            panel.model.source = PanelModel.Source.allCases.first { $0.rawValue.lowercased() == parts[1] } ?? .music
            panel.model.query = parts[2]
        default: NSLog("Cantica demo: unknown command \(c)")
        }
    }

    // MARK: YouTube in browsers (optional)

    /// Follows a YouTube tab while it plays: every 1.5 s while playing (so the
    /// notch and lyrics stay in sync), every 4 s while paused, and not at all
    /// once nothing has played for a while. Sound starting wakes it again.
    private var youtubeQuietSince: Date?

    private func startYouTubeWatch() {
        guard settings.youtube, showing, youtubeTimer == nil, BrowserMusic.anyRunning else { return }
        // The system Now Playing reader already covers every browser; scripting
        // Safari/Chrome every 1.5 s on top of it only costs battery.
        guard !SystemNowPlaying.shared.isHealthy else { return }
        ensureTap()
        youtubeQuietSince = nil
        scheduleYouTubeCheck(after: 0.1)
    }

    private func scheduleYouTubeCheck(after delay: TimeInterval) {
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.checkYouTube() }
        t.tolerance = delay * 0.2
        RunLoop.main.add(t, forMode: .common)
        youtubeTimer = t
    }

    private func stopYouTubeWatch() {
        youtubeTimer?.invalidate()
        youtubeTimer = nil
    }

    private func checkYouTube() {
        youtubeTimer = nil
        let nativePlaying = nowPlaying.isPlaying && nowPlaying.app != "YouTube"
        guard settings.youtube, showing, !nativePlaying, BrowserMusic.anyRunning else {
            if !settings.youtube || !BrowserMusic.anyRunning { setPolledBrowser(nil) }
            return
        }
        BrowserMusic.poll { [weak self] state in
            guard let self else { return }
            self.setPolledBrowser(state)
            let playing = state?.playing ?? false
            if playing { self.youtubeQuietSince = nil } else if self.youtubeQuietSince == nil { self.youtubeQuietSince = Date() }
            // Quiet for 30 s (or no YouTube tab at all): stop asking until sound starts again.
            if state == nil || (self.youtubeQuietSince.map { Date().timeIntervalSince($0) > 30 } ?? false) {
                if state == nil { self.setPolledBrowser(nil) }
                return
            }
            self.scheduleYouTubeCheck(after: playing ? 1.5 : 4)
        }
    }

    // MARK: System state

    private func setLocked(_ v: Bool) {
        guard v != locked else { return }
        locked = v
        Diag.log("locked=\(v)")
        // YouTube's rules: no playing where the video can't be seen.
        if v, YouTubePlayer.shared.isPlaying { YouTubePlayer.shared.send(.pause) }
        lockCheck?.invalidate()
        lockCheck = nil
        if v { // an unlock notification can go missing; check the real state too
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                if !Self.sessionLocked { Diag.log("unlock noticed by polling"); self?.setLocked(false) }
            }
            RunLoop.main.add(t, forMode: .common)
            lockCheck = t
        }
        presenceChanged()
    }

    private var lockCheck: Timer?
    private static var sessionLocked: Bool {
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (d?["CGSSessionScreenIsLocked"] as? Bool) ?? ((d?["CGSSessionScreenIsLocked"] as? Int) ?? 0 != 0)
    }

    private func setAsleep(_ v: Bool) {
        guard v != asleep else { return }
        asleep = v
        Diag.log("asleep=\(v)")
        presenceChanged()
    }

    /// Lock, unlock, display sleep or wake: swap the overlays and stop or resume work.
    private func presenceChanged() {
        if !showing { sleepLoop(); stopYouTubeWatch() }
        rebuildOverlays()
        ensureTap(retry: true)
        updateActivity()
        if showing { nowPlaying.refresh() } // catch up on anything missed
        updateLyrics()
        wake()
    }

    /// Keeps macOS from napping the app while it is keeping time with a song.
    /// Idle system sleep is still allowed.
    private func updateActivity() {
        let want = showing && nowPlaying.isPlaying
        if want, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Keeping the light and lyrics in time with music")
        } else if !want, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    private func updatePower() {
        let type = IOPSGetProvidingPowerSourceType(nil)?.takeRetainedValue() as String?
        onBattery = type == "Battery Power"
        tap.analyzer.interval = lowPower ? 0.08 : (onBattery ? 0.05 : 0.033)
        lockCard.model.sceneFPS = lowPower ? 12 : (onBattery ? 15 : 24)
        if link != nil { wake() }
        if levelTimer != nil { stopLevels(); updateLevels() }
    }

    private func updateHotKey() {
        hotKey = settings.hotkey ? HotKey.controlOptionSpace { [weak self] in self?.openOrClosePanel() } : nil
        // ⌥Space: search from anywhere (full-screen apps too); Enter plays the top result, Esc closes.
        searchKey = searchShortcut ? HotKey.optionSpace { [weak self] in self?.searchFromAnywhere() } : nil
    }

    /// macOS sends screen-change notices in bursts (and for our own windows),
    /// so rebuild only once things settle and only if a display really changed.
    /// Rebuilding on every notice recreated the notch windows dozens of times a
    /// second: lyrics flickered, lagged and the panel jumped.
    private var screenKey = ""
    private static func currentScreenKey() -> String {
        NSScreen.screens.map { "\($0.frame) \($0.safeAreaInsets.top) \($0.backingScaleFactor)" }.joined(separator: "|")
    }
    private var screenWork: DispatchWorkItem?
    private func screensMaybeChanged() {
        screenWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let key = Self.currentScreenKey()
            guard key != self.screenKey else { return }
            Diag.log("screens changed: \(key)")
            self.rebuildOverlays()
            self.updateLyrics()
        }
        screenWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private func settingsChanged() {
        rebuildOverlays()
        updateHotKey()
        ensureTap()
        if settings.edge == .off { sleepLoop() }
        if !settings.youtube {
            stopYouTubeWatch()
            if !browserFromSystem && !browserFromApp { nowPlaying.setBrowser(nil) } // only the tab reading goes
        } else { startYouTubeWatch() }
        wake()
        updateLyrics()
        callChanged(CallMonitor.shared.micInUse)
        refreshPrefs()
    }

    // MARK: Settings and Setup windows

    private func setUpPrefs() {
        let p = prefs
        p.lyricOffset = { [weak self] in self?.lyricOffset ?? 0 }
        p.nudgeLyrics = { [weak self] d in self?.nudge(d) }
        p.spotifyConnected = { SpotifyAPI.shared.isConnected }
        p.connectSpotify = { [weak self] in self?.connectSpotify() }
        p.disconnectSpotify = { SpotifyAPI.shared.disconnect() }
        p.runSelfTest = { [weak self] in self?.startSelfTest() }
        p.testGlow = { [weak self] in
            guard let self else { return }
            self.testUntil = CACurrentMediaTime() + 4
            self.wake()
        }
        p.fullScreenLyrics = { [weak self] in self?.showFullScreenLyrics() }
        p.allowPlayers = { [weak self] in self?.allowPlayers() }
        p.allowAudio = { [weak self] in self?.allowAudio() }
        p.allowKeys = { [weak self] in
            // macOS shows its own prompt and the Accessibility list; Cantica is added there for you to switch on.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(opts),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            self?.checkSetup()
        }
        p.openSetup = { [weak self] in self?.showSetup() }
        p.openSettings = { [weak self] in self?.showSettings() }
        p.finishSetup = { [weak self] in
            self?.settings.setupDone = true
            self?.setupWindow.close()
        }
        setupWindow.onFocus = { [weak self] in self?.checkSetup() }
        setupWindow.onClose = { [weak self] in self?.settings.setupDone = true }
        settingsWindow.onFocus = { [weak self] in self?.prefs.refresh() }
    }

    private func refreshPrefs() { prefs.refresh() }

    func showSettings() { settingsWindow.show() }

    func showSetup() {
        setupWindow.show()
        checkSetup()
    }

    /// Fills in the ✓ on each Setup row.
    private func checkSetup() {
        let p = prefs
        if let st = Self.playerPermission(ask: false) { p.playersAllowed = st == noErr }
        else if nowPlaying.automationDenied { p.playersAllowed = false }
        p.audioAllowed = UserDefaults.standard.bool(forKey: "audioAllowed") && tapError == nil
        p.keysAllowed = AXIsProcessTrusted()
    }

    /// Can we script a running Music / Spotify? noErr = yes, -1743 = refused, -1744 = not asked yet;
    /// nil when neither is open (nothing to ask yet).
    private static func playerPermission(ask: Bool) -> OSStatus? {
        var result: OSStatus?
        for app in ["Music", "Spotify"] where Player.isRunning(app) {
            let target = NSAppleEventDescriptor(bundleIdentifier: Player.bundleID(app))
            guard let desc = target.aeDesc else { continue }
            let st = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
            if st == noErr { return st }
            result = st
        }
        return result
    }

    /// Asks macOS for permission to control Music / Spotify (opening them hidden first if needed).
    private func allowPlayers() {
        let installed = ["Spotify", "Music"].filter(Player.isInstalled)
        guard !installed.isEmpty else { prefs.playersNote = "Install Music or Spotify first."; return }
        if Self.playerPermission(ask: false) == OSStatus(errAEEventNotPermitted) {
            // Refused once already: macOS only lets you change that in System Settings.
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            return
        }
        var wait = 0.0
        for app in installed where !Player.isRunning(app) {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.bundleID(app)) else { continue }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            cfg.hides = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg)
            wait = 3
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + wait) { [weak self] in
            let st = Self.playerPermission(ask: true)
            DispatchQueue.main.async {
                self?.prefs.playersAllowed = st.map { $0 == noErr }
                self?.nowPlaying.refresh()
            }
        }
    }

    /// Starts the sound tap once so macOS asks about audio, then lets it rest.
    private func allowAudio() {
        UserDefaults.standard.set(true, forKey: "audioOptIn")
        tap.start { [weak self] error in
            guard let self else { return }
            if let error { self.tapError = error.localizedDescription }
            else { self.tapError = nil; UserDefaults.standard.set(true, forKey: "audioAllowed") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.ensureTap() // stops it again unless music is playing
            self.prefs.audioAllowed = self.tapError == nil
            if self.tapError != nil {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
            }
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        // What's playing (click to open the player).
        if let t = nowPlaying.track {
            let head = action("\(nowPlaying.isPlaying ? "▶︎" : "❚❚")  \(t.title)") { $0.togglePanel() }
            menu.addItem(head)
            menu.addItem(disabled("     \(t.artist.isEmpty ? t.app : t.artist) · \(lyricsState)"))
        } else if nowPlaying.isPlaying {
            menu.addItem(disabled("▶︎  Playing in \(nowPlaying.app ?? "your player")"))
        } else {
            menu.addItem(disabled(nowPlaying.stateUnknown ? "Can't read Spotify or Music" : "Play something in Spotify or Music"))
        }
        // Only when something needs fixing.
        if let tapError {
            menu.addItem(action("⚠︎ Allow audio access…") { _ in
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
            })
            menu.addItem(disabled("     \(tapError)"))
        }
        if nowPlaying.automationDenied {
            menu.addItem(action("⚠︎ Allow access to Music / Spotify…") { _ in
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
            })
        } else if nowPlaying.track == nil, let e = nowPlaying.lastError {
            menu.addItem(disabled("     " + (e.count > 60 ? String(e.prefix(60)) + "…" : e)))
        }
        menu.addItem(.separator())

        let open = action(panel.isExpanded ? "Close player" : "Open player") { $0.openOrClosePanel() }
        if settings.hotkey {
            open.keyEquivalent = " "
            open.keyEquivalentModifierMask = [.control, .option]
        }
        menu.addItem(open)
        let find = action("Search") { $0.searchFromAnywhere() }
        if settings.searchShortcut {
            find.keyEquivalent = " "
            find.keyEquivalentModifierMask = [.option]
        }
        menu.addItem(find)
        menu.addItem(.separator())
        let prefsItem = action("Settings…") { $0.showSettings() }
        prefsItem.keyEquivalent = ","
        menu.addItem(prefsItem)
        menu.addItem(action("Setup…") { $0.showSetup() })
        menu.addItem(.separator())
        menu.addItem(action("About Cantica") { $0.showAbout() })
        menu.addItem(action(pausedByUser ? "Resume Cantica" : "Pause Cantica") { me in me.setPausedByUser(!me.pausedByUser) })
        menu.addItem(NSMenuItem(title: "Quit Cantica", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// The standard macOS About panel: icon, version, credits and a privacy line.
    private func showAbout() {
        let credits = NSMutableAttributedString()
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        func add(_ text: String, link: String? = nil) {
            var a: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style]
            if let link, let url = URL(string: link) { a[.link] = url }
            credits.append(NSAttributedString(string: text, attributes: a))
        }
        add("Your music, in the notch.\n\n")
        add("Lyrics from ")
        add("LRCLIB", link: "https://lrclib.net")
        add(". Nothing you play or search is collected: everything stays on your Mac, apart from the lyrics, artwork and search requests the app makes for the song.\n\n")
        add("github.com/rvrdn-mn/cantica", link: "https://github.com/rvrdn-mn/cantica")
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private func nudge(_ d: Double) {
        lyricOffset += d
        syncModels()
        updateLyrics()
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    private func action(_ title: String, _ run: @escaping (AppDelegate) -> Void) -> NSMenuItem {
        ClosureItem(title: title) { [weak self] _ in if let self { run(self) } }
    }

}

/// NSMenuItem that runs a closure.
final class ClosureItem: NSMenuItem {
    private let handler: (NSMenuItem) -> Void
    init(title: String, handler: @escaping (NSMenuItem) -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run(_ sender: NSMenuItem) { handler(sender) }
}

// MARK: Self-test

/// "Run self-test" in the menu: goes through every feature on mute, takes a
/// picture of each pane, then shows a pass/fail list. Everything goes back the
/// way it was (sound, what was playing). Files: ~/Library/Logs/Cantica Self-Test/
private var selfTestOn = false
/// `--probe` only: parts switched off to see what each one costs.
private var probeOff: Set<String> = []
private var selfTestHold = true // the run keeps the notch open, except while checking auto-close

extension AppDelegate {
    var selfTestRunning: Bool { selfTestOn }

    func startSelfTest() {
        guard !selfTestOn else { return }
        selfTestOn = true
        Task { @MainActor in
            await runSelfTest()
            selfTestOn = false
        }
    }

    private static func osa(_ src: String) -> NSAppleEventDescriptor? {
        NSAppleScript(source: src)?.executeAndReturnError(nil)
    }

    /// Music's and Spotify's own volume sliders (only players already open; nothing is
    /// launched), so a test run can put them back exactly as it found them.
    static func playerVolumes() -> [String: Int] {
        var out: [String: Int] = [:]
        for app in ["Music", "Spotify"] where Player.isRunning(app) {
            if let v = osa("tell application \"\(app)\" to sound volume") { out[app] = Int(v.int32Value) }
        }
        return out
    }
    static func restoreVolumes(_ volumes: [String: Int]) {
        for (app, v) in volumes where Player.isRunning(app) {
            _ = osa("tell application \"\(app)\" to set sound volume to \(v)")
        }
        if !volumes.isEmpty { Diag.log("test run: player volumes put back \(volumes)") }
    }

    /// Songs spread through your library (so none is simply "the next track" in Music), for tests.
    static func librarySongs(_ want: Int) async -> [(r: SearchResult, d: Double)] {
        let src = """
        tell application "Music"
            set out to ""
            set n to count of tracks of library playlist 1
            set picked to 0
            repeat with i from 1 to n by 7
                if picked ≥ \(want) or i > 700 then exit repeat
                set t to track i of library playlist 1
                try
                    if (duration of t) > 60 and (duration of t) < 600 and (kind of t) does not contain "video" then
                        set out to out & (persistent ID of t) & "‖" & (name of t) & "‖" & (artist of t) & "‖" & (duration of t) & linefeed
                        set picked to picked + 1
                    end if
                end try
            end repeat
            return out
        end tell
        """
        let raw: String = await withCheckedContinuation { c in
            Player.scriptQueue.async { c.resume(returning: Self.osa(src)?.stringValue ?? "") }
        }
        return raw.split(separator: "\n").compactMap {
            let p = $0.components(separatedBy: "‖")
            guard p.count == 4, let d = Double(p[3].replacingOccurrences(of: ",", with: ".")) else { return nil }
            return (SearchResult(id: p[0], title: p[1], artist: p[2], kind: .library), d)
        }
    }

    /// Real end-to-end checks of the notch's queue. Each scenario plays a real
    /// song, jumps to its last seconds and watches what plays next.
    @MainActor private func queueSelfTest(check report: (String, Bool, String) -> Void, info: (String) -> Void,
                                          wait: (Double) async -> Void, until: (Double, () -> Bool) async -> Double?,
                                          secs: (Double?) -> String, hush: @escaping () -> Void, ytPick: SearchResult?) async {
        func check(_ name: String, _ ok: Bool, _ note: String = "") { report(name, ok, note) }
        let m = panel.model
        let savedQueue = m.queue
        defer { m.queue = savedQueue; updateQueueTimer() }
        let songs = await Self.librarySongs(4)
        guard songs.count >= 4 else {
            check("Queue: plays queued songs", false, "need 4 songs in your Music library to test (found \(songs.count))")
            return
        }
        let (a, b, c, d) = (songs[0], songs[1], songs[2], songs[3])
        func playing(_ r: SearchResult) -> Bool { nowPlaying.isPlaying && nowPlaying.track?.title == r.title }
        func start(_ s: (r: SearchResult, d: Double)) async -> Bool {
            m.queue = []
            let already = playing(s.r)
            send(.playTrack(s.r.id))
            if already { await wait(1.5) } // it restarts: a seek sent sooner lands before the restart
            return await until(12) { playing(s.r) } != nil
        }
        func toEnd(_ s: (r: SearchResult, d: Double), left: Double = 5) async {
            Player.send(.seek(s.d - left), app: "Music") { [weak self] in self?.nowPlaying.refresh() }
            await wait(0.6)
        }
        let musicWasShuffling = Self.osa("tell application \"Music\" to shuffle enabled")?.booleanValue ?? false
        if musicWasShuffling { _ = Self.osa("tell application \"Music\" to set shuffle enabled to false") }
        defer { if musicWasShuffling { _ = Self.osa("tell application \"Music\" to set shuffle enabled to true") } }

        // Q1. One queued song plays when the song ends, not Music's next or Autoplay.
        if await start(a) {
            m.enqueue(b.r)
            await toEnd(a)
            let t = await until(12) { playing(b.r) }
            check("Queue: queued song plays after the song ends", t != nil,
                  t != nil ? "\(b.r.title), \(secs(t)) after jumping to 5 s before the end" : "played “\(nowPlaying.track?.title ?? "nothing")” instead")
            check("Queue: played song leaves the queue", !m.queue.contains(b.r))
        } else { check("Queue: start a song in Music", false, a.r.title) }

        // Q2. Two queued songs play in the order they were added.
        if await start(a) {
            m.enqueue(c.r); m.enqueue(b.r)
            check("Queue: same song can't be added twice", { m.enqueue(c.r); return m.queue.count == 2 }())
            await toEnd(a)
            let first = await until(12) { playing(c.r) }
            await toEnd(c)
            var second: Double?
            if first != nil { second = await until(12) { playing(b.r) } }
            check("Queue: two songs play in order", first != nil && second != nil,
                  first == nil ? "first didn't play" : (second == nil ? "second didn't play (\(nowPlaying.track?.title ?? "-"))" : ""))
        }

        // Q3. Pausing near the end is not the end.
        if await start(a) {
            m.enqueue(b.r)
            await toEnd(a, left: 9)
            send(.pause)
            await wait(10)
            check("Queue: pausing near the end doesn't skip", !nowPlaying.isPlaying && nowPlaying.track?.title == a.r.title && m.queue.first == b.r,
                  nowPlaying.track?.title ?? "")
            send(.playPause)
            let t = await until(15) { playing(b.r) }
            check("Queue: after resuming, the queued song still plays at the end", t != nil, secs(t))
        }

        // Q4. Next (notch button, swipe) plays the queued song.
        if await start(a) {
            m.enqueue(d.r)
            send(.next)
            let t = await until(8) { playing(d.r) }
            check("Queue: Next plays the queued song", t != nil, secs(t))
        }

        // Q4b. The keyboard's Next key (a real media-key press, as from F9) plays the queued
        // song: the notch takes the key before Music sees it.
        if await start(a) {
            m.enqueue(c.r)
            await wait(0.3)
            if MediaKeyTap.shared.isInstalled {
                lastQueueReason = ""
                MediaKey.press(MediaKey.next, own: false)
                let t = await until(8) { playing(c.r) }
                check("Queue: keyboard Next key plays the queued song", t != nil && lastQueueReason == "media key",
                      t == nil ? "played “\(nowPlaying.track?.title ?? "nothing")”" : "\(secs(t)) (\(lastQueueReason))")
            } else if !AXIsProcessTrusted() { // optional permission, not a failure
                info("Keyboard Next key not tested: allow it in Setup (Accessibility)")
            } else {
                check("Queue: keyboard Next key plays the queued song", false, "Accessibility is on but the key tap didn't start")
            }
        }

        // Q4c. Next from AirPods / Control Center / Siri can't be caught, only seen after Music
        // moved on. Stand-in: Music told to skip by a script, while it's in the background.
        if await start(a) {
            m.enqueue(c.r)
            if Self.isFrontmost("Music") { NSApp.activate(ignoringOtherApps: true) }
            await wait(4.5) // a few seconds into the song, and past the notch's own command
            lastQueueReason = ""
            _ = Self.osa("tell application \"Music\" to next track")
            let t = await until(10) { playing(c.r) }
            if t == nil, nowPlaying.track?.title == a.r.title {
                // Music had nothing after this song, so it didn't move on: nothing to see.
                info("Next from AirPods / Control Center not tested: Music had no next song to skip to")
            } else {
                check("Queue: Next from AirPods / Control Center plays the queued song", t != nil && lastQueueReason.hasPrefix("skipped"),
                      t == nil ? "played “\(nowPlaying.track?.title ?? "nothing")”" : "\(secs(t)) (\(lastQueueReason))")
            }
        }

        // Q4d. The same skip with Music's window in front is the user choosing there: kept.
        if let music = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first, await start(a) {
            let front = NSWorkspace.shared.frontmostApplication
            m.enqueue(c.r)
            music.activate()
            let up = await until(4) { Self.isFrontmost("Music") }
            await wait(4.5)
            _ = Self.osa("tell application \"Music\" to next track")
            let moved = await until(6) { nowPlaying.isPlaying && nowPlaying.track?.title != a.r.title }
            await wait(5) // time for the queue to (wrongly) take over
            let kept = moved != nil && !playing(c.r) && m.queue.first == c.r
            if up != nil, moved == nil, !playing(c.r) {
                info("A pick in Music's own window not tested: Music had no next song to skip to")
            } else {
                check("Queue: a pick in Music's own window is kept", up != nil && kept,
                      up == nil ? "couldn't bring Music forward" : moved == nil ? "Music didn't move on" :
                      kept ? (nowPlaying.track?.title ?? "") : "the queue took over (\(lastQueueReason))")
            }
            if let front, front.bundleIdentifier != "com.apple.Music" { front.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            await wait(0.5)
        }

        // Q5. A song taken out of the queue is not played.
        if await start(a) {
            m.enqueue(c.r)
            m.dequeue(c.r)
            await toEnd(a)
            await wait(8)
            check("Queue: removed song isn't played", !playing(c.r), nowPlaying.track?.title ?? "")
        }

        // Q6. Across apps: Music → YouTube in the notch → Music.
        if let yt = ytPick, await start(a) {
            m.enqueue(yt)
            m.enqueue(b.r)
            await toEnd(a)
            let t = await until(25) { hush(); return YouTubePlayer.shared.isPlaying && nowPlaying.app == "YouTube" }
            check("Queue: Music → queued YouTube song", t != nil, secs(t))
            let musicStopped = await until(5) { !(Self.osa("tell application \"Music\" to player state is playing")?.booleanValue ?? false) }
            check("Queue: Music pauses when YouTube takes over", musicStopped != nil)
            // YouTube may show an ad first (it can't be skipped from here); the seek rightly
            // waits for it, so let the video itself start before timing the handoff.
            // Stop waiting if the video was given up on (a player error moves on to the next song).
            let started = await until(90) { hush(); return (YouTubePlayer.shared.videoStarted && !YouTubePlayer.shared.adShowing) || !YouTubePlayer.shared.isActive }
            let skipped = !YouTubePlayer.shared.isActive
            if t != nil {
                check("Queue: queued YouTube video really plays", !skipped,
                      skipped ? "skipped to “\(nowPlaying.track?.title ?? "-")”" : (started == nil ? "ad or load still running after 90 s" : secs(started)))
            }
            if t != nil, !skipped, let dur = nowPlaying.track?.duration, dur > 10 {
                YouTubePlayer.shared.send(.seek(dur - 4))
                let back = await until(20) { hush(); return playing(b.r) }
                check("Queue: YouTube → queued Music song", back != nil, back == nil ? "still \(nowPlaying.app ?? "-")" : secs(back))
                check("Queue: YouTube stops when Music takes over", !YouTubePlayer.shared.isPlaying)
            }
            YouTubePlayer.shared.stop()
        } else if ytPick == nil { info("Queue across apps not tested: no YouTube result") }

        // Q7b. A jump to the end made in Music itself (its scrubber, Control Center),
        // which Music doesn't announce: the queued song must still win.
        if await start(a) {
            await wait(2.5) // past any read caused by starting it
            m.enqueue(c.r)
            _ = Self.osa("tell application \"Music\" to set player position to \(Int(a.d) - 5)")
            let t = await until(14) { playing(c.r) }
            check("Queue: seek made in Music itself, queued song still plays", t != nil,
                  t == nil ? "played “\(nowPlaying.track?.title ?? "-")”" : secs(t))
        }

        // Q8. Spotify (only if it's open).
        if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty {
            send(.playSpotify("spotify:track:0VjIjW4GlUZAMYd2vXMi3b", nil)) // Blinding Lights
            if await until(12, { nowPlaying.app == "Spotify" && nowPlaying.isPlaying }) != nil, let dur = nowPlaying.track?.duration, dur > 10 {
                m.queue = []
                m.enqueue(b.r)
                Player.send(.seek(dur - 5), app: "Spotify") { [weak self] in self?.nowPlaying.refresh() }
                let t = await until(15) { playing(b.r) }
                check("Queue: Spotify → queued Music song", t != nil, secs(t))
                let spotifyStopped = !(Self.osa("tell application \"Spotify\" to player state is playing")?.booleanValue ?? false)
                check("Queue: Spotify pauses when Music takes over", spotifyStopped)
            } else { info("Spotify open but didn't play; Spotify queue not tested") }
        } else { info("Spotify isn't open; Spotify queue not tested") }

        send(.pause)
        m.queue = []
    }

    @MainActor private func runSelfTest() async {
        let fm = FileManager.default
        let dir = ProcessInfo.processInfo.environment["CANTICA_SELFTEST_DIR"].map { URL(fileURLWithPath: $0) } // tests
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Cantica Self-Test")
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var rows: [String] = [], fails = 0, shot = 0
        func check(_ name: String, _ ok: Bool, _ note: String = "") {
            rows.append("\(ok ? "✓" : "✗")  \(name)\(note.isEmpty ? "" : " — " + note)")
            if !ok { fails += 1 }
            Diag.log("selftest \(ok ? "pass" : "FAIL"): \(name) \(note)")
        }
        func info(_ text: String) { rows.append("·  " + text) }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func until(_ timeout: Double, _ cond: () -> Bool) async -> Double? {
            let start = Date()
            while Date().timeIntervalSince(start) < timeout {
                if cond() { return Date().timeIntervalSince(start) }
                await wait(0.1)
            }
            return nil
        }
        func secs(_ t: Double?) -> String { t.map { String(format: "%.1f s", $0) } ?? "timed out" }
        func snap(_ name: String) {
            shot += 1
            for w in NSApp.windows where w.isVisible && w.frame.width > 60 && w.frame.height > 20 {
                guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                let file = String(format: "%02d-%@-%d.png", shot, name, w.windowNumber)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(file))
            }
        }

        // Sound off for the whole run; remember what was playing, and each player's own volume.
        let volumes0 = Self.playerVolumes()
        defer { Self.restoreVolumes(volumes0) } // however the run ends
        let wasMuted = Self.osa("output muted of (get volume settings)")?.booleanValue ?? false
        _ = Self.osa("set volume with output muted")
        // Where muting isn't allowed (a sandbox), YouTube is held at volume 0 instead.
        let muted = Self.osa("output muted of (get volume settings)")?.booleanValue == true
        func hush() { if !muted { YouTubePlayer.shared.setVolume(0) } }
        let before = (app: nowPlaying.app, playing: nowPlaying.isPlaying, track: nowPlaying.track)
        Diag.log("selftest start: \(before.app ?? "-") playing=\(before.playing)")
        let started = Date()

        // 1. Reading the player.
        check("Music and Spotify access", !nowPlaying.automationDenied,
              nowPlaying.automationDenied ? "turned off in Privacy & Security › Automation" : "")
        if let t = before.track { info("Playing: \(t.title) — \(t.artist) in \(t.app)") } else { info("Nothing was playing") }

        // 2. Opening the notch.
        if !panel.isExpanded { togglePanel() }
        let opened = await until(2) { panel.isExpanded }
        check("Notch opens", opened != nil)
        await wait(0.6); snap("open")

        // 3. Lyrics.
        panel.model.tab = .lyrics
        await wait(0.6); snap("lyrics")
        if before.track != nil { check("Lyrics for this song", !lines.isEmpty, lyricsState) }
        let known = await Lyrics.fetch(for: Track(app: "Music", title: "Blinding Lights", artist: "The Weeknd", duration: 200))
        check("Lyrics search", known.count > 5, "\(known.count) lines")

        // 4. Up Next: suggestions and the queue.
        panel.model.tab = .upNext
        loadSuggestions()
        let sugT = await until(20) { !panel.model.listsLoading }
        let sug = panel.model.suggestions
        if before.track != nil {
            check("Suggestions", !sug.isEmpty, sug.isEmpty ? secs(sugT) : "\(sug.count) songs from \(Set(sug.map(\.artist)).count) artists, \(secs(sugT))")
        }
        let probe = SearchResult(id: "selftest", title: "Self-test song", artist: "Cantica", kind: .youtube)
        panel.model.queue.append(probe)
        await wait(0.6); snap("upnext")
        check("Add to queue", panel.model.queue.contains(probe))
        panel.model.queue.removeAll { $0 == probe }
        check("Remove from queue", !panel.model.queue.contains(probe))
        updateQueueTimer()

        // 5. Playlists and Notch Searches.
        let pl = await withCheckedContinuation { c in Player.playlists { c.resume(returning: $0) } }
        panel.model.playlists = pl
        panel.model.tab = .playlists
        await wait(0.6); snap("playlists")
        check("Your playlists", !pl.isEmpty, "\(pl.count)")

        // 6. Search in each app, plus ⌥Space.
        var ytPick: SearchResult?
        for source in PanelModel.Source.allCases {
            let q = source == .youtube ? "Blinding Lights The Weeknd" : "Blinding Lights"
            var closed = false
            func ask() async -> Double? {
                panel.model.enterSearch()
                panel.model.source = source
                panel.model.results = []
                panel.model.query = q
                search(q, source)
                return await until(20) {
                    if panel.model.mode != .search { closed = true; return true } // a click elsewhere closed the notch
                    return !panel.model.searching && !panel.model.results.isEmpty
                }
            }
            var t = await ask()
            if closed { info("Search \(source.rawValue): the notch was closed mid-search (a click?), asked again"); closed = false; t = await ask() }
            if closed { t = nil }
            check("Search \(source.rawValue)", t != nil, t == nil ? (closed ? "the notch kept closing" : "no results") : "\(panel.model.results.count) results, \(secs(t))")
            if source == .youtube { ytPick = panel.model.results.first { $0.kind == .youtube && !SavedSongs.needsLookup($0) } }
            await wait(0.4); snap("search-\(source.rawValue.lowercased())")
        }
        check("⌥Space shortcut", searchKey != nil, searchShortcut ? "" : "turned off in More")

        // 7. Charts in each app.
        for source in PanelModel.Source.allCases {
            // Spotify's charts open in the Spotify app; YouTube's need a key to list here.
            if source == .spotify || (source == .youtube && !BrowserMusic.hasKey) { continue }
            guard let chart = Charts.basic(for: source).first else { check("Charts \(source.rawValue)", false, "none listed"); continue }
            let songs = await Charts.songs(chart)
            check("Charts \(source.rawValue)", !songs.isEmpty, "\(chart.name): \(songs.count) songs")
        }
        panel.model.source = .music
        panel.model.query = ""
        panel.model.showCharts = true
        panel.model.loadChartList(.music) // what the charts button does
        _ = await until(15) { !panel.model.listsLoading }
        check("Charts list", !panel.model.chartList.isEmpty, "\(panel.model.chartList.count) charts")
        await wait(0.5); snap("charts")

        // 8. Meaning (on-device translation).
        switch await Meaning.translate(["Te quiero mucho", "¿Dónde estás?"], from: Locale.Language(identifier: "es")) {
        case let .lines(l): check("Lyrics meaning", !l.isEmpty, l.first ?? "")
        case let .needsDownload(name): info("Lyrics meaning works; \(name) needs a one-time download")
        case let .unavailable(why): check("Lyrics meaning", false, why)
        }

        // 9. ♥ state.
        if let app = before.app, app == "Music" || app == "Spotify" {
            let ex = await withCheckedContinuation { c in Player.extras(app: app) { c.resume(returning: $0) } }
            check("♥ and shuffle readable in \(app)", ex != nil)
        }

        // 10. Full-screen lyrics.
        showFullScreenLyrics()
        await wait(1.2); snap("fullscreen")
        lockCard.hideFullScreen()

        // 11. YouTube in the notch, then back to the app that was playing.
        if let yt = ytPick {
            playYouTubeHere(yt)
            let t = await until(25) { hush(); return YouTubePlayer.shared.isPlaying }
            check("YouTube plays in the notch", t != nil, secs(t))
            let shown = await until(5) { hush(); return nowPlaying.app == "YouTube" }
            check("Notch shows the YouTube song", shown != nil, nowPlaying.track?.title ?? "")
            if !panel.isExpanded { togglePanel() }
            panel.model.tab = .lyrics
            await wait(0.8); snap("youtube")
            YouTubePlayer.shared.stop()
            if let app = before.app, app == "Music" || app == "Spotify", before.playing {
                Player.send(.playPause, app: app)
                let back = await until(10) { nowPlaying.app == app && nowPlaying.isPlaying }
                check("Back to \(app) after YouTube", back != nil, secs(back))
            }
        } else if !BrowserMusic.hasKey {
            info("YouTube in the notch not tested: it needs your own YouTube key (Settings)")
        } else {
            check("YouTube plays in the notch", false, "no YouTube result to play")
        }

        // 11b. Smoothness: how often the open panel redraws, and how long the main
        // thread ever stalls, while music plays with lyrics showing.
        if !panel.isExpanded { togglePanel() }
        panel.model.tab = .lyrics
        do {
            var redraws = 0
            let sub = panel.model.objectWillChange.sink { redraws += 1 }
            let meter0 = panel.model.meter.changes
            let hitch = HitchMeter()
            await wait(8)
            hitch.stop()
            sub.cancel()
            let rate = Double(redraws) / 8
            check("Open panel redraws calmly", rate <= 3, String(format: "%.1f redraws/s (level meter alone %.0f/s)", rate, Double(panel.model.meter.changes - meter0) / 8))
            check("No stalls while playing", hitch.worst < 0.12, String(format: "worst %.0f ms, %d over 50 ms", hitch.worst * 1000, hitch.over50))
            let hitch2 = HitchMeter()
            for _ in 0..<6 { collapsePanel(); await wait(0.35); togglePanel(); await wait(0.35) }
            hitch2.stop()
            check("Open/close 6× without stalls", hitch2.worst < 0.12, String(format: "worst %.0f ms", hitch2.worst * 1000))
        }

        // 11c. The queue, for real: songs are played in Music (muted), skipped to
        // their last seconds, and we check what actually plays next.
        await queueSelfTest(check: check, info: info, wait: wait, until: until, secs: secs, hush: hush, ytPick: ytPick)

        // 12. Auto-close: off keeps the open notch; on starts its timer.
        let d = UserDefaults.standard, savedAuto = d.object(forKey: "autoClose")
        if !panel.isExpanded { togglePanel() }
        selfTestHold = false
        d.set(false, forKey: "autoClose"); hoverUpdate()
        let stays = hoverTimer == nil
        d.set(true, forKey: "autoClose"); hoverUpdate()
        let closes = hoverTimer != nil
        hoverTimer?.invalidate(); hoverTimer = nil
        selfTestHold = true
        if let savedAuto { d.set(savedAuto, forKey: "autoClose") } else { d.removeObject(forKey: "autoClose") }
        check("Auto-close off keeps the notch open", stays && closes, stays ? (closes ? "" : "on didn't start the timer") : "it would close")

        // 13. Settings and Setup windows.
        let seenSetup = d.object(forKey: "setupDone")
        showSettings()
        await wait(1.2); snap("settings")
        check("Settings window opens", settingsWindow.isOpen)
        settingsWindow.close()
        showSetup()
        await wait(1.5); snap("setup")
        check("Setup window opens", setupWindow.isOpen)
        setupWindow.close()
        await wait(0.3)
        if let seenSetup { d.set(seenSetup, forKey: "setupDone") } else { d.removeObject(forKey: "setupDone") }

        // Put everything back.
        collapsePanel()
        if let app = before.app, app == "Music" || app == "Spotify", !before.playing, nowPlaying.isPlaying {
            Player.send(.pause, app: app)
        }
        await wait(1)
        if !muted { info("Couldn't mute the Mac; YouTube was held at volume 0") }
        if !wasMuted { _ = Self.osa("set volume without output muted") }

        let total = rows.filter { $0.hasPrefix("✓") || $0.hasPrefix("✗") }.count
        let head = fails == 0 ? "All \(total) checks passed" : "\(fails) of \(total) checks failed"
        let report = head + String(format: " (%.0f s)\n\n", Date().timeIntervalSince(started)) + rows.joined(separator: "\n") + "\n"
        try? report.write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        Diag.log("selftest done: \(head)")

        if CommandLine.arguments.contains("--selftest") { return } // run from a script: the report file is enough
        let a = NSAlert()
        a.messageText = head
        a.informativeText = rows.joined(separator: "\n")
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Show pictures")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(dir) }
    }
}

/// Measures how late the main thread runs a 20 ms timer: a late tick is a
/// moment the app (animations, clicks) froze. Used by the self-test.
final class HitchMeter {
    private var timer: Timer?
    private var last = CACurrentMediaTime()
    private(set) var worst: Double = 0
    private(set) var over50 = 0
    init() {
        let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    private func tick() {
        let now = CACurrentMediaTime()
        let late = now - last - 0.02
        last = now
        if late > worst { worst = late }
        if late > 0.05 { over50 += 1 }
    }
    func stop() { timer?.invalidate(); timer = nil }
}

// MARK: Stress test

/// `open "Cantica.app" --args --stress [minutes]`: a much heavier run than
/// the self-test. 1) every remaining feature end to end, 2) minutes of random,
/// often rapid-fire use (play, skip, seek, queue, search, open/close, lock,
/// sleep, calls, full screen) while checking the rules that must always hold,
/// 3) the queue again after the chaos, 4) CPU and memory while playing and idle.
/// Sound is muted throughout. Report: ~/Library/Logs/Cantica Self-Test/stress.txt;
/// stress-trail.txt lists every step as it happens (the last line names the culprit if it crashes).
extension AppDelegate {
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1_000_000
    }
    private static func osaAsync(_ src: String) async -> NSAppleEventDescriptor? {
        await withCheckedContinuation { c in Player.scriptQueue.async { c.resume(returning: Self.osa(src)) } }
    }
    private static func appPlaying(_ app: String) async -> Bool {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: app == "Music" ? "com.apple.Music" : "com.spotify.client").isEmpty else { return false }
        return await osaAsync("tell application \"\(app)\" to (player state is playing)")?.booleanValue ?? false
    }

    /// `--probe`: CPU while playing (notch closed) after 20 rounds of each kind of use, to find
    /// anything that keeps running after it should have stopped. Writes probe.txt.
    @MainActor private func runProbe() async {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Cantica Self-Test/probe.txt")
        var out = ""
        func write(_ line: String) { out += line + "\n"; try? out.write(to: url, atomically: true, encoding: .utf8); Diag.log("probe: " + line) }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000)) }
        let wasMuted = Self.osa("output muted of (get volume settings)")?.booleanValue ?? false
        _ = Self.osa("set volume with output muted")
        _ = Self.osa("tell application \"Music\" to play")
        func measure(_ name: String) async {
            collapsePanel(); panel.model.tab = .none
            await wait(4)
            let c0 = Self.cpuSeconds(); await wait(15)
            let cpu = (Self.cpuSeconds() - c0) / 15 * 100
            let vis = NSApp.windows.filter { $0.isVisible }.count
            write(String(format: "%-22@ %5.1f%%  windows %d (%d visible)", name as NSString, cpu, NSApp.windows.count, vis))
        }
        await measure("start")
        let useRounds = CommandLine.arguments.contains("--probe-use")
        if useRounds {
        for _ in 0..<20 { showFullScreenLyrics(); await wait(0.4); lockCard.hideFullScreen(); await wait(0.2) }
        await measure("full screen ×20")
        for _ in 0..<20 { setLocked(true); await wait(0.4); setLocked(false); await wait(0.2) }
        await measure("lock/unlock ×20")
        for _ in 0..<20 { setAsleep(true); await wait(0.3); setAsleep(false); await wait(0.2) }
        await measure("sleep/wake ×20")
        for _ in 0..<20 { rebuildOverlays(); await wait(0.1) }
        await measure("display change ×20")
        for i in 0..<20 {
            if !panel.isExpanded { togglePanel() }
            panel.model.tab = [.lyrics, .upNext, .playlists, .search, .none][i % 5]
            await wait(0.4); collapsePanel(); await wait(0.2)
        }
        await measure("open/close ×20")
        for _ in 0..<10 { callChanged(true); await wait(0.3); callChanged(false); await wait(0.3) }
        await measure("call ×10")
        for _ in 0..<5 { send(.next); await wait(3) }
        await measure("next song ×5")
        }
        await measure("again")
        // What does each part cost while playing?
        func without(_ parts: Set<String>) async {
            probeOff = parts
            sleepLoop(); ensureTap(); updateLevels(); updateLyrics(); wake()
            await measure("without " + parts.sorted().joined(separator: "+"))
        }
        await without(["meter"])
        await without(["glow"])
        await without(["lyrics"])
        await without(["meter", "glow"])
        await without(["meter", "glow", "lyrics"])
        await without(["meter", "glow", "lyrics", "tap"])
        probeOff = []
        sleepLoop(); ensureTap(); updateLevels(); updateLyrics(); wake()
        _ = Self.osa("tell application \"Music\" to pause")
        if !wasMuted { _ = Self.osa("set volume without output muted") }
        write("done")
    }

    func startStressTest() {
        guard !selfTestOn else { return }
        selfTestOn = true
        Task { @MainActor in
            await runStressTest()
            selfTestOn = false
        }
    }

    @MainActor private func runStressTest() async {
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Cantica Self-Test")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let trailURL = dir.appendingPathComponent("stress-trail.txt")
        fm.createFile(atPath: trailURL.path, contents: nil)
        let trail = try? FileHandle(forWritingTo: trailURL)
        let started = Date()
        func step(_ s: String) {
            let line = String(format: "%7.1f  %@\n", Date().timeIntervalSince(started), s)
            trail?.write(Data(line.utf8))
            try? trail?.synchronize()
        }
        var rows: [String] = [], fails = 0
        func check(_ name: String, _ ok: Bool, _ note: String = "") {
            rows.append("\(ok ? "✓" : "✗")  \(name)\(note.isEmpty ? "" : " — " + note)")
            if !ok { fails += 1 }
            step("\(ok ? "pass" : "FAIL") \(name) \(note)")
            Diag.log("stress \(ok ? "pass" : "FAIL"): \(name) \(note)")
        }
        func info(_ t: String) { rows.append("·  " + t); step(t) }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000)) }
        func until(_ timeout: Double, _ cond: () -> Bool) async -> Double? {
            let t0 = Date()
            while Date().timeIntervalSince(t0) < timeout {
                if cond() { return Date().timeIntervalSince(t0) }
                await wait(0.1)
            }
            return nil
        }
        let minutes = Double(ProcessInfo.processInfo.environment["CANTICA_STRESS_MIN"] ?? "")
            ?? CommandLine.arguments.drop(while: { $0 != "--stress" }).dropFirst().first.flatMap(Double.init) ?? 10
        let volumes0 = Self.playerVolumes() // random use scrolls the volume: put it back at the end
        let wasMuted = Self.osa("output muted of (get volume settings)")?.booleanValue ?? false
        _ = Self.osa("set volume with output muted")
        let muted = Self.osa("output muted of (get volume settings)")?.booleanValue == true
        func hush() { if !muted { YouTubePlayer.shared.setVolume(0) } }
        let mem0 = Self.footprintMB()
        let windows0 = NSApp.windows.count
        let m = panel.model
        step("start: \(String(format: "%.0f", mem0)) MB, \(windows0) windows, \(minutes) min of random use")

        func finish() {
            Self.restoreVolumes(volumes0)
            if !wasMuted { _ = Self.osa("set volume without output muted") }
            let total = rows.filter { $0.hasPrefix("✓") || $0.hasPrefix("✗") }.count
            let head = fails == 0 ? "All \(total) stress checks passed" : "\(fails) of \(total) stress checks failed"
            let report = head + String(format: " (%.0f min)\n\n", Date().timeIntervalSince(started) / 60) + rows.joined(separator: "\n") + "\n"
            try? report.write(to: dir.appendingPathComponent("stress.txt"), atomically: true, encoding: .utf8)
            step("done: \(head)")
            try? trail?.close()
            Diag.log("stress done: \(head)")
        }

        let songs = await Self.librarySongs(8)
        guard songs.count >= 4 else {
            check("Songs to test with", false, "need 4+ songs in the Music library (found \(songs.count))")
            return finish()
        }
        let ytSongs = await BrowserMusic.search("lofi hip hop chill").filter { $0.kind == .youtube }.prefix(4)
        func playing(_ r: SearchResult) -> Bool { nowPlaying.isPlaying && nowPlaying.track?.title == r.title }
        func start(_ s: (r: SearchResult, d: Double)) async -> Bool {
            let already = playing(s.r)
            send(.playTrack(s.r.id))
            if already { await wait(1.5) } // it restarts: a seek sent sooner lands before the restart
            return await until(12) { playing(s.r) } != nil
        }

        // ── 1. Features the self-test doesn't cover ──
        _ = await start(songs[0])
        if !panel.isExpanded { togglePanel() }
        await wait(0.5)

        // Lock and unlock (the real session isn't locked, so the 2 s unlock check also runs).
        setLocked(true)
        await wait(0.8)
        check("Lock: notch player hides", !panel.isExpanded && panel.model.mode == .hidden, "\(panel.model.mode)")
        check("Lock: lock-screen scene shows while playing", settings.lockStyle == .off || lockCard.isShowing)
        let unlocked = await until(5) { !locked }
        check("Lock: missed unlock is noticed by itself", unlocked != nil, unlocked.map { String(format: "%.1f s", $0) } ?? "stuck locked")
        check("Unlock: scene goes, notch comes back", !lockCard.isShowing && panel.model.mode == restingMode)

        // Display sleep and wake: all drawing stops, then resumes.
        setAsleep(true)
        await wait(0.5)
        check("Display sleep: drawing stops", link == nil && levelTimer == nil && panel.model.mode == .hidden,
              [link != nil ? "edge glow still ticking" : "", levelTimer != nil ? "meter still running" : "",
               panel.model.mode != .hidden ? "notch still \(panel.model.mode)" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        setAsleep(false)
        await wait(1.5)
        check("Wake: notch back", panel.model.mode == restingMode, "\(panel.model.mode)")

        // A call: notch hides, music ducks to a quarter, then everything comes back.
        if settings.quietDuringCalls {
            let v0 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: $0?.volume ?? -1) } }
            callChanged(true)
            await wait(2)
            let v1 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: $0?.volume ?? -1) } }
            check("Call: notch hides", panel.model.mode == .hidden)
            check("Call: music ducks", v0 > 8 ? v1 <= v0 / 4 + 1 : true, "\(v0) → \(v1)")
            callChanged(false)
            await wait(2)
            let v2 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: $0?.volume ?? -1) } }
            check("Call over: volume restored exactly", v2 == v0, "\(v0) → \(v2)")
            check("Call over: notch back", panel.model.mode == restingMode)
        } else { info("Quiet during calls is off; call handling not tested") }

        // Two-finger scroll on the notch changes the volume.
        do {
            let v0 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: $0?.volume ?? -1) } }
            let dir: CGFloat = v0 > 60 ? -1 : 1
            for _ in 0..<10 { scrollVolume(dir * 3); await wait(0.03) }
            await wait(1)
            let v1 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: $0?.volume ?? -1) } }
            check("Scroll changes volume", dir > 0 ? v1 > v0 : v1 < v0, "\(v0) → \(v1)")
            Player.send(.setVolume(v0), app: "Music")
            await wait(0.5)
        }

        // ♥ and shuffle: toggle, check, toggle back.
        for (name, cmd, get) in [("♥", PlayerCommand.toggleLove, { (e: PlayerExtras?) -> Bool? in e?.loved }),
                                 ("Shuffle", .toggleShuffle, { (e: PlayerExtras?) -> Bool? in e?.shuffle })] {
            let a = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: get($0)) } }
            guard let a else { info("\(name) not readable"); continue }
            send(cmd); await wait(1.2)
            let b = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: get($0)) } }
            send(cmd); await wait(1.2)
            let c2 = await withCheckedContinuation { c in Player.extras(app: "Music") { c.resume(returning: get($0)) } }
            check("\(name) toggles and toggles back", b == !a && c2 == a, "\(a) → \(String(describing: b)) → \(String(describing: c2))")
        }

        // Playlists: open one, its songs load, play it.
        let pls = await withCheckedContinuation { c in Player.playlists { c.resume(returning: $0) } }
        var plOK = false
        for name in pls.prefix(6) where name != Player.notchSearchesName {
            let tracks = await withCheckedContinuation { c in Player.playlistTracks(name) { c.resume(returning: $0) } }
            guard let first = tracks.first else { continue }
            send(.playPlaylistInOrder(name))
            let t = await until(10) { nowPlaying.isPlaying && nowPlaying.track?.title == first.title }
            check("Playlist plays from the notch", t != nil, "\(name): \(tracks.count) songs")
            plOK = true
            break
        }
        if !plOK { info("No playlist with songs to test") }

        // Save to playlist: the list of playlists loads.
        m.saveTargets = []
        loadSaveTargets()
        let st = await until(15) { !m.saveTargets.isEmpty || m.saveNeedsSignIn }
        check("Save to playlist: choices load", st != nil && !m.saveTargets.isEmpty, m.saveNeedsSignIn ? "needs Apple Music sign-in" : "\(m.saveTargets.count)")

        // Hover: pointer over the notch opens it; leaving closes it.
        _ = await start(songs[1])
        collapsePanel(); await wait(0.4)
        pointerInNotch = true; hoverUpdate()
        let hov = await until(1.5) { panel.isExpanded }
        check("Hover opens the notch", hov != nil)
        pointerInNotch = false; hoverUpdate()
        let left = await until(3) { !panel.isExpanded }
        check("Moving away closes it", left != nil || panel.pointerInside || hotspot.pointerInside)

        // Full-screen lyrics opens and closes.
        showFullScreenLyrics()
        await wait(1)
        check("Full-screen lyrics opens", lockCard.fullScreenShowing)
        lockCard.hideFullScreen()
        await wait(0.5)
        check("Full-screen lyrics closes", !lockCard.fullScreenShowing)

        // Display changes (plugging a monitor in/out) rebuild the overlays without piling up windows.
        do {
            let w0 = NSApp.windows.count
            let h = HitchMeter()
            for _ in 0..<15 { rebuildOverlays(); await wait(0.05) }
            await wait(1); h.stop()
            check("Display changes ×15: no window pile-up", NSApp.windows.count <= w0 + 1, "\(w0) → \(NSApp.windows.count)")
            check("Display changes ×15: no stalls", h.worst < 0.15, String(format: "worst %.0f ms", h.worst * 1000))
        }

        // Windows after every feature has been shown once: the overlays, notch, menus and
        // pages exist now (at launch some aren't built yet), so this is what random use must keep.
        let windowsSettled = NSApp.windows.count
        let settledWindows = Set(NSApp.windows.map { ObjectIdentifier($0) })

        // ── 2. Random use, fast and slow, checking the rules that must always hold ──
        var actions = 0, settleChecks = 0, tooMany = 0, mismatch = 0, dupes = 0, lockedOpen = 0
        var worstHitch: (ms: Double, after: String) = (0, "")
        var last = "start"
        let deadline = Date().addingTimeInterval(minutes * 60)
        let queries = ["love", "night drive", "a", "ñandú", "💜", "", "the the the", String(repeating: "x", count: 200)]
        var memPeak = mem0
        while Date() < deadline {
            let burst = Int.random(in: 0..<10) == 0 // sometimes a flurry of taps
            let n = burst ? Int.random(in: 5...20) : 1
            for _ in 0..<n {
                let h = HitchMeter()
                let s = songs.randomElement()!
                switch Int.random(in: 0..<24) {
                case 0, 1: last = "play \(s.r.title)"; send(.playTrack(s.r.id))
                case 2: if let y = ytSongs.randomElement() { last = "play YouTube \(y.title)"; playResult(y) }
                case 3: last = "play/pause"; send(.playPause)
                case 4: last = "next"; send(.next)
                case 5: last = "previous"; send(.previous)
                case 6: let d = nowPlaying.track?.duration ?? 100; let t = Double.random(in: 0...max(1, d)); last = "seek \(Int(t))"; send(.seek(t))
                case 7: if let d = nowPlaying.track?.duration, d > 10 { last = "seek near end"; send(.seek(d - Double.random(in: 1...6))) }
                case 8, 9: let r = Bool.random() ? s.r : (ytSongs.randomElement() ?? s.r); last = "enqueue \(r.title)"; m.enqueue(r)
                case 10: if let r = m.queue.randomElement() { last = "dequeue \(r.title)"; m.dequeue(r) }
                case 11: last = "play all"; m.playAll(songs.shuffled().prefix(3).map { $0.r })
                case 12, 13: last = "open/close"; togglePanel()
                case 14: let tabs: [PanelModel.Tab] = [.lyrics, .search, .playlists, .upNext, .save, .none]
                    let t = tabs.randomElement()!; last = "tab \(t)"; if !panel.isExpanded { togglePanel() }; m.tab = t
                    if t == .upNext { loadSuggestions() }; if t == .playlists { m.loadPlaylists() }; if t == .save { loadSaveTargets() }
                case 15: let q = queries.randomElement()!, src = PanelModel.Source.allCases.randomElement()!
                    last = "search \(src.rawValue) “\(q.prefix(20))”"; m.enterSearch(); m.source = src; m.query = q; search(q, src)
                case 16: last = "volume scroll"; scrollVolume(CGFloat.random(in: -20...20))
                case 17: last = "lock"; setLocked(true)
                case 18: last = "sleep/wake"; setAsleep(true); await wait(Double.random(in: 0...0.5)); setAsleep(false)
                case 19: if settings.quietDuringCalls { last = "call"; callChanged(true); await wait(Double.random(in: 0...1)); callChanged(false) }
                case 20: last = "full screen"; showFullScreenLyrics(); await wait(Double.random(in: 0.2...1)); lockCard.hideFullScreen()
                case 21: last = "display change"; rebuildOverlays()
                case 22: last = "meaning"; m.showMeaning.toggle()
                default: last = "hover"; pointerInNotch.toggle(); hoverUpdate()
                }
                actions += 1
                step(last)
                hush()
                await wait(burst ? Double.random(in: 0.02...0.15) : Double.random(in: 0.3...2.0))
                h.stop()
                if h.worst * 1000 > worstHitch.ms { worstHitch = (h.worst * 1000, last) }
                if dupesIn(m.queue) { dupes += 1; step("RULE: duplicate in queue") }
                if locked && panel.isExpanded { lockedOpen += 1; step("RULE: player open while locked") }
            }
            // Rules that hold once things settle.
            do {
                pointerInNotch = false
                await wait(3.5)
                hush()
                settleChecks += 1
                let music = await Self.appPlaying("Music"), spotify = await Self.appPlaying("Spotify")
                let yt = YouTubePlayer.shared.isPlaying
                if [music, spotify, yt].filter({ $0 }).count > 1 {
                    tooMany += 1
                    step("RULE: more than one player playing (Music \(music), Spotify \(spotify), YouTube \(yt)) after \(last)")
                }
                if music, !yt {
                    nowPlaying.refresh(); await wait(0.8)
                    let real = await Self.osaAsync("tell application \"Music\" to name of current track")?.stringValue
                    // Only if Music is still the one playing: the queue may have handed off meanwhile.
                    let stillMusic = await Self.appPlaying("Music") && !YouTubePlayer.shared.isPlaying
                    if stillMusic, let real, nowPlaying.track?.title != real {
                        mismatch += 1
                        step("RULE: notch shows “\(nowPlaying.track?.title ?? "-")” but Music plays “\(real)” after \(last)")
                    }
                }
                memPeak = max(memPeak, Self.footprintMB())
            }
        }
        setLocked(false)
        check("Random use: \(actions) actions in \(Int(minutes)) min", true)
        check("Never two players at once", tooMany == 0, "\(tooMany) of \(settleChecks) checks")
        check("Notch always shows what Music really plays", mismatch == 0, "\(mismatch) of \(settleChecks)")
        check("Queue never holds a song twice", dupes == 0, "\(dupes)")
        check("Player never open while locked", lockedOpen == 0, "\(lockedOpen)")
        check("No stall over 150 ms", worstHitch.ms < 150, String(format: "worst %.0f ms after “%@”", worstHitch.ms, worstHitch.after))

        // ── 2b. Bursts: 2–5 picks across Music and YouTube within 0.3 s (Next with songs
        // queued, or picks from the list). Once it settles, only the last pick's player plays.
        var burstBad = 0
        let bursts = 6
        for b in 0..<bursts {
            m.queue = []
            let n = Int.random(in: 2...5)
            var lastPick = ""
            for i in 0..<n {
                let r = (i + b) % 2 == 0 || ytSongs.isEmpty ? songs[Int.random(in: 0..<songs.count)].r : ytSongs.randomElement()!
                if Bool.random() { m.enqueue(r); send(.next) } else { playResult(r) }
                lastPick = r.kind == .youtube ? "YouTube" : "Music"
                await wait(0.3 / Double(n))
            }
            step("burst of \(n) picks, last in \(lastPick)")
            for _ in 0..<16 { await wait(0.5); hush() } // let late commands land
            let music = await Self.appPlaying("Music"), spotify = await Self.appPlaying("Spotify")
            let yt = YouTubePlayer.shared.isPlaying
            let playingNow = [music ? "Music" : nil, spotify ? "Spotify" : nil, yt ? "YouTube" : nil].compactMap { $0 }
            if playingNow != [lastPick] {
                burstBad += 1
                step("RULE: after a burst ending in \(lastPick), playing: \(playingNow.isEmpty ? "nothing" : playingNow.joined(separator: " + "))")
            }
        }
        YouTubePlayer.shared.stop()
        check("Bursts of picks: only the last one plays", burstBad == 0, "\(burstBad) of \(bursts) bursts")

        // ── 3. After all that, the queue still works ──
        m.queue = []
        if await start(songs[2]) {
            m.enqueue(songs[3].r)
            Player.send(.seek(songs[2].d - 5), app: "Music") { [weak self] in self?.nowPlaying.refresh() }
            let t = await until(14) { playing(songs[3].r) }
            check("Queue still works after the chaos", t != nil, t == nil ? "played “\(nowPlaying.track?.title ?? "-")”" : "")
        } else { check("Queue still works after the chaos", false, "couldn't start a song") }

        // ── 4. Battery: CPU and memory, playing with the notch closed, then paused ──
        collapsePanel()
        m.tab = .none
        await wait(3)
        var c0 = Self.cpuSeconds(); await wait(60); hush()
        let playingCPU = (Self.cpuSeconds() - c0) / 60 * 100
        check("CPU while playing after all that (notch closed)", playingCPU < 4, String(format: "%.1f%%", playingCPU))
        send(.pause)
        YouTubePlayer.shared.stop()
        await wait(5)
        c0 = Self.cpuSeconds(); await wait(60)
        let idleCPU = (Self.cpuSeconds() - c0) / 60 * 100
        check("CPU while paused", idleCPU < 1, String(format: "%.1f%%", idleCPU))
        let mem1 = Self.footprintMB()
        check("Memory doesn't keep growing", mem1 - mem0 < 150, String(format: "%.0f → %.0f MB (peak %.0f)", mem0, mem1, memPeak))
        let added = NSApp.windows.filter { !settledWindows.contains(ObjectIdentifier($0)) }
            .map { "\(type(of: $0))\($0.isVisible ? "" : " (hidden)")" }
        check("Windows don't pile up", NSApp.windows.count <= windowsSettled + 2,
              "\(windowsSettled) → \(NSApp.windows.count)" + (added.isEmpty ? "" : "; new: " + added.joined(separator: ", ")))

        finish()
    }

    private func dupesIn(_ q: [SearchResult]) -> Bool { Set(q.map(\.id)).count != q.count }
}

import AppKit
import SwiftUI
import WebKit

/// Plays YouTube songs inside the app with YouTube's official embedded player
/// (the IFrame Player API), so picking a YouTube result never opens a browser tab.
///
/// YouTube's rules for apps: the video must be on screen while it plays (no
/// hidden or audio-only player), at least 200×200, with nothing drawn over it.
/// So the video shows in the open notch, and while the notch is closed it plays
/// in a small window (or pauses, if you chose that in Settings).
///
/// Speed: the player page is loaded ahead of time (when you search YouTube),
/// and every song after that is switched in place (loadVideoById), so a pick
/// starts without loading a whole page. The page is freed after a few idle minutes.
/// Videos whose owners don't allow embedding open on youtube.com instead.
final class YouTubePlayer: NSObject, WKNavigationDelegate {
    static let shared = YouTubePlayer()

    private(set) var state: BrowserMusic.State?
    private(set) var videoID: String?
    var onChange: (BrowserMusic.State?) -> Void = { _ in }
    /// A song came to its end (the app picks what plays next).
    var onEnded: (Track) -> Void = { _ in }
    /// The small video window was asked to open the notch.
    var onOpenNotch: () -> Void = {}

    private var web: WKWebView?
    private var poll: Timer?
    private var idleSince = Date()
    private var playerReady = false
    private var pickedAt: Date?
    private var endedFor: String?
    /// The video already loaded a second time after a player error (once per pick).
    private var retriedFor: String?
    /// A seek asked for before the video itself started (an ad or still
    /// loading, when the player would drop it): applied once it starts.
    private var pendingSeek: Double?
    private var seekAppliedAt: Date?
    /// When a song was last picked here (others shouldn't pause it right then).
    private(set) var startedAt = Date.distantPast

    var isActive: Bool { web != nil && state != nil }
    var isPlaying: Bool { state?.playing ?? false }

    // MARK: Playing

    /// Load the player now (silently) so the next pick starts at once.
    func warm() {
        guard web == nil else { idleSince = Date(); return }
        ensureWeb()
        schedulePoll(1)
        Diag.log("youtube in app: warming")
    }

    /// The player was only loaded ahead of a pick: free it.
    func releaseWarm() {
        guard web != nil, state == nil else { return }
        Diag.log("youtube in app: warm page released")
        stop()
    }

    /// Starts a video and shows it straight away.
    func play(videoID id: String, title: String, artist: String, duration: Double) {
        guard BrowserMusic.isVideoID(id) else { Diag.log("youtube in app: refused odd video id"); return }
        let wasWarm = web != nil
        ensureWeb()
        videoID = id
        endedFor = nil
        retriedFor = nil
        pendingSeek = nil
        seekAppliedAt = nil
        pickedAt = Date()
        startedAt = Date()
        idleSince = Date()
        var t = BrowserMusic.parse(title: title, url: "")
        if t.artist.isEmpty { t.artist = Self.cleanChannel(artist) }
        t.duration = duration
        t.artURL = BrowserMusic.thumbnail(videoID: id)
        state = BrowserMusic.State(track: t, playing: true, position: 0, duration: duration > 0 ? duration : nil)
        place() // on screen before it starts (YouTube: no autoplay in a hidden player)
        onChange(state)
        let cued = cuedID == id
        cuedID = nil
        // The page queues it if YouTube's script is still loading.
        web?.evaluateJavaScript("notchLoad('\(id)', true, \(cued))")
        Diag.log("youtube in app: picked \(id) \(title) (\(cued ? "cued" : (playerReady ? "in place" : (wasWarm ? "player still loading" : "cold load"))))")
        schedulePoll(0.25)
    }

    /// The likely pick (the top search result), loaded but not played, so
    /// choosing it starts almost at once.
    private var cuedID: String?
    func precue(_ id: String) {
        guard BrowserMusic.isVideoID(id), playerReady, state == nil, cuedID != id else { return }
        cuedID = id
        web?.evaluateJavaScript("notchLoad('\(id)', false, false)")
    }

    func send(_ command: PlayerCommand) {
        guard let web else { return }
        let js: String
        switch command {
        case .playPause: js = "if (p.getPlayerState() === 1) p.pauseVideo(); else p.playVideo();"
        case .pause: js = "p.pauseVideo();"
        case .next: js = "p.seekTo(p.getDuration() - 0.2, true);" // ends it; the app picks what's next
        case .previous: js = "p.seekTo(0, true);"
        case let .seek(t): js = "p.seekTo(\(max(0, t)), true);"
        default: return
        }
        if var s = state {
            switch command {
            case .pause: s.playing = false
            case .playPause: s.playing.toggle()
            case let .seek(t): s.position = t
            default: break
            }
            state = s
            place() // a play from the closed notch brings the video window first
            onChange(s)
        }
        web.evaluateJavaScript("(function(){ var p = window.notchPlayer; if (!p || !p.getPlayerState) return; \(js) })()")
        if case let .seek(t) = command, pickedAt != nil { pendingSeek = max(0, t) }
        schedulePoll(0.25)
    }

    func pause() { if isPlaying { send(.pause) } }

    /// 0...1 of the player's own volume (used to duck during calls).
    func setVolume(_ v: Double) {
        web?.evaluateJavaScript("(function(){ var p = window.notchPlayer; if (p && p.setVolume) { p.unMute(); p.setVolume(\(Int(max(0, min(1, v)) * 100))); } })()")
    }

    /// The current video on youtube.com instead (pauses it here).
    func openInBrowser() {
        guard let id = videoID, let url = URL(string: "https://www.youtube.com/watch?v=\(id)&t=\(Int(state?.position ?? 0))s") else { return }
        pause()
        NSWorkspace.shared.open(url)
    }

    // MARK: Reading the player

    private func schedulePoll(_ interval: TimeInterval) {
        poll?.invalidate()
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in self?.read() }
        t.tolerance = min(0.1, interval * 0.2)
        RunLoop.main.add(t, forMode: .common)
        poll = t
    }

    private func read() {
        guard let web else { return }
        web.evaluateJavaScript("notchSnap()") { [weak self] result, _ in
            guard let self else { return }
            self.apply(result as? String)
            let fast = self.pickedAt.map { Date().timeIntervalSince($0) < 3 } ?? false
            // Last seconds of a song: look often, so its end (and the queue) is never missed.
            let nearEnd = self.state.map { s in s.playing && (s.duration ?? 0) > 10 && (s.duration ?? 0) - (s.position ?? 0) < 8 } ?? false
            self.schedulePoll(fast || nearEnd || self.pendingSeek != nil ? 0.25 : (self.isPlaying ? 1 : 3))
        }
    }

    private func apply(_ json: String?) {
        guard let json, let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
        playerReady = true
        let id = (o["id"] as? String) ?? ""
        let ps = o["s"] as? Int ?? -1 // 1 playing, 2 paused, 3 buffering, 0 ended, -1/5 not started
        let pos = o["pos"] as? Double ?? 0
        guard var s = state else {
            if Date().timeIntervalSince(idleSince) > 180 { stop() } // warm and unused
            return
        }
        // The player may report the previous video for a moment after a switch.
        if !id.isEmpty, id != videoID, pickedAt.map({ Date().timeIntervalSince($0) < 6 }) ?? false { return }
        // The embedded player can't say whether an ad is on; the video itself has
        // started once its own clock moves.
        let videoRunning = ps == 1 && pos > 0.3 && (id.isEmpty || id == videoID)
        adShowing = ps == 1 && pos <= 0.3 && pickedAt != nil
        if let p = pickedAt, videoRunning {
            Diag.log(String(format: "youtube in app: video started after %.2f s", Date().timeIntervalSince(p)))
            pickedAt = nil
        } else if let p = pickedAt, ps == -1 || ps == 5, Date().timeIntervalSince(p) > 1.5 {
            web?.evaluateJavaScript("(function(){ var p = window.notchPlayer; if (p && p.playVideo) p.playVideo(); })()")
        }
        // The video itself is playing: now the held seek can land.
        if pickedAt == nil, videoRunning, seekAppliedAt == nil, let t = pendingSeek {
            seekAppliedAt = Date()
            web?.evaluateJavaScript("(function(){ var p = window.notchPlayer; if (p && p.seekTo) p.seekTo(\(t), true); })()")
            Diag.log(String(format: "youtube in app: seek to %.1f s held until it started", t))
        }
        if pickedAt == nil {
            s.position = pos
            if let t = pendingSeek {
                let landed = abs(pos - t) < 3
                let givenUp = seekAppliedAt.map { Date().timeIntervalSince($0) > 3 } ?? false
                if seekAppliedAt != nil, landed || givenUp || ps == 0 { pendingSeek = nil; seekAppliedAt = nil } else { s.position = t }
            }
            if let d = o["d"] as? Double, d > 0 { s.duration = d; s.track.duration = d }
        }
        let wasPlaying = s.playing
        s.playing = ps == 1 || ps == 3 || (pickedAt != nil && ps != 2)
        if s.playing { idleSince = Date() } else if Date().timeIntervalSince(idleSince) > 180 { stop(); return } // battery
        if s.playing != state?.playing { Diag.log("youtube in app: \(s.track.title) playing=\(s.playing)") }
        state = s
        if s.playing != wasPlaying { place() }
        onChange(s)
        if ps == 0, endedFor != videoID {
            endedFor = videoID
            onEnded(s.track)
        }
    }

    /// Messages from the page: state changes arrive at once (between polls), and errors.
    fileprivate func message(_ body: Any) {
        guard let o = body as? [String: Any], let e = o["e"] as? String else { return }
        switch e {
        case "ready":
            playerReady = true
            Diag.log("youtube in app: player ready")
        case "state":
            schedulePoll(0.05)
        case "error":
            let code = o["code"] as? Int ?? 0
            Diag.log("youtube in app: player error \(code) for \(videoID ?? "?")")
            guard let id = videoID, let s = state else { return }
            // "Invalid parameter" / "HTML5 player error" can come once right after a cold
            // load, for a video that plays fine: load it again before giving up on it.
            if code == 2 || code == 5, retriedFor != id {
                retriedFor = id
                Diag.log("youtube in app: retrying \(id)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.videoID == id, self.state != nil else { return }
                    self.web?.evaluateJavaScript("notchLoad('\(id)', true, false)")
                    self.schedulePoll(0.25)
                }
                return
            }
            switch code {
            case 101, 150, 152, 153:
                // The owner doesn't allow this video outside YouTube: play it there.
                stop()
                if let url = URL(string: "https://www.youtube.com/watch?v=\(id)") { NSWorkspace.shared.open(url) }
            default:
                // Gone, private or unplayable: move on to whatever is next.
                endedFor = id
                onEnded(s.track)
            }
        default: break
        }
    }

    private static func cleanChannel(_ c: String) -> String {
        c.replacingOccurrences(of: "VEVO", with: "").replacingOccurrences(of: " - Topic", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// Probably an ad before the video (the embedded player doesn't say); a seek waits for it.
    private(set) var adShowing = false
    /// The picked video itself has started (not still loading or in an ad).
    var videoStarted: Bool { state != nil && pickedAt == nil }

    /// Frees the player.
    func stop() {
        adShowing = false
        poll?.invalidate()
        poll = nil
        web?.stopLoading()
        web?.removeFromSuperview()
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "notch")
        web = nil
        holder?.orderOut(nil)
        holder = nil
        miniSoon?.cancel()
        mini?.orderOut(nil)
        videoID = nil
        playerReady = false
        pickedAt = nil
        pendingSeek = nil
        seekAppliedAt = nil
        cuedID = nil
        if state != nil { state = nil; onChange(nil) }
        Diag.log("youtube in app: player freed")
    }

    // MARK: Where the video is shown

    /// The video's spot in the open notch, when it's showing.
    private weak var host: YouTubeHost?
    /// Keeps a paused or warming player loaded, off screen. Nothing plays from here.
    private var holder: NSPanel?
    /// The small window the video plays in while the notch is closed.
    private var mini: MiniVideoWindow?
    private var miniSoon: DispatchWorkItem?

    fileprivate func dock(_ h: YouTubeHost) {
        host = h
        place()
    }

    fileprivate func undock(_ h: YouTubeHost) {
        guard host === h else { return }
        host = nil
        // "Pause when the notch closes": stop before it would play out of sight.
        if Settings.shared.youTubeWhenHidden == .pause, isPlaying { send(.pause); return }
        place()
    }

    /// Puts the player where it can be seen whenever it plays: the notch if
    /// open, else the small window. Paused or warming, it waits off screen.
    private func place() {
        guard let web else { return }
        let target: NSView
        if let host {
            target = host
            mini?.orderOut(nil)
        } else if isPlaying, let m = mini, m.isVisible {
            target = m.videoView
        } else if isPlaying {
            // The notch may be about to show it (a pick from the open panel): give it a
            // moment before bringing up the small window, so that doesn't flash.
            target = ensureHolder()
            miniSoon?.cancel()
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.host == nil, self.isPlaying, let web = self.web else { return }
                let m = self.mini ?? MiniVideoWindow(onOpen: { [weak self] in self?.onOpenNotch() }, onClose: { [weak self] in self?.stop() })
                self.mini = m
                m.videoView.addSubview(web)
                web.frame = m.videoView.bounds
                web.autoresizingMask = [.width, .height]
                m.show()
            }
            miniSoon = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        } else {
            mini?.orderOut(nil)
            target = ensureHolder()
        }
        if web.superview !== target {
            target.addSubview(web)
            web.frame = target.bounds
            web.autoresizingMask = [.width, .height]
        }
    }

    private func ensureHolder() -> NSView {
        if let v = holder?.contentView { return v }
        let p = OffscreenPanel(contentRect: CGRect(x: -3000, y: -3000, width: 356, height: 200),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient]
        p.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 356, height: 200))
        p.orderFrontRegardless() // a real window keeps the page loaded at full speed
        holder = p
        return p.contentView!
    }

    private final class OffscreenPanel: NSPanel {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    // MARK: Web view

    /// YouTube's embedded player needs to know which site embeds it (it shows
    /// "error 153" without a referrer), so the page is given this address.
    fileprivate static let embedOrigin = URL(string: "https://rvrdn-mn.github.io/cantica/")!

    private static let page = """
    <!DOCTYPE html><html><head><meta charset="utf-8">
    <meta name="referrer" content="strict-origin-when-cross-origin">
    <style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}#p{position:absolute;inset:0;width:100%;height:100%}</style>
    </head><body><div id="p"></div><script>
    var ready = false, wanted = null;
    function post(o) { try { window.webkit.messageHandlers.notch.postMessage(o); } catch (e) {} }
    function notchLoad(id, play, cued) {
      if (!ready) { wanted = {id: id, play: play}; return; }
      var p = window.notchPlayer;
      if (play && cued) p.playVideo(); else if (play) p.loadVideoById(id); else p.cueVideoById(id);
    }
    function notchSnap() {
      var p = window.notchPlayer;
      if (!ready || !p || !p.getPlayerState) return null;
      var m = (p.getVideoUrl ? p.getVideoUrl() : '').match(/[?&]v=([\\w-]{11})/);
      return JSON.stringify({id: m ? m[1] : '', s: p.getPlayerState(), pos: p.getCurrentTime(), d: p.getDuration()});
    }
    function onYouTubeIframeAPIReady() {
      window.notchPlayer = new YT.Player('p', {
        width: '100%', height: '100%',
        playerVars: {playsinline: 1, controls: 0, rel: 0, iv_load_policy: 3, fs: 0, disablekb: 1, origin: location.origin},
        events: {
          onReady: function () { ready = true; post({e: 'ready'}); if (wanted) { notchLoad(wanted.id, wanted.play, false); wanted = null; } },
          onStateChange: function (ev) { post({e: 'state', s: ev.data}); },
          onError: function (ev) { post({e: 'error', code: ev.data}); }
        }
      });
    }
    var tag = document.createElement('script'); tag.src = 'https://www.youtube.com/iframe_api'; document.head.appendChild(tag);
    </script></body></html>
    """

    /// Passes page messages on without the page holding on to the player.
    private final class MessageRelay: NSObject, WKScriptMessageHandler {
        weak var owner: YouTubePlayer?
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            // Only Cantica's own page may talk to the app, never a frame inside it.
            guard m.frameInfo.isMainFrame, m.frameInfo.securityOrigin.host == YouTubePlayer.embedOrigin.host else { return }
            owner?.message(m.body)
        }
    }

    private func ensureWeb() {
        guard web == nil else { return }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let relay = MessageRelay()
        relay.owner = self
        cfg.userContentController.add(relay, name: "notch")
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 356, height: 200), configuration: cfg)
        w.navigationDelegate = self
        w.loadHTMLString(Self.page, baseURL: Self.embedOrigin)
        web = w
        playerReady = false
        idleSince = Date()
        place()
    }

    /// Links inside the player ("Watch on YouTube", the channel) open in the browser.
    @MainActor func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let isMain = action.targetFrame?.isMainFrame ?? true
        let url = action.request.url
        let leaving = isMain && url != nil && url?.host != Self.embedOrigin.host && url?.scheme != "about"
        if action.navigationType == .linkActivated || leaving {
            if let url, url.scheme == "https" { NSWorkspace.shared.open(url) }
            return .cancel
        }
        return .allow
    }
}

// MARK: - The video in the open notch

/// The video's spot in the notch panel: the player moves in while it's on screen.
final class YouTubeHost: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { YouTubePlayer.shared.dock(self) } else { YouTubePlayer.shared.undock(self) }
    }
}

struct YouTubeVideo: NSViewRepresentable {
    func makeNSView(context: Context) -> YouTubeHost { YouTubeHost(frame: CGRect(x: 0, y: 0, width: 380, height: 214)) }
    func updateNSView(_ v: YouTubeHost, context: Context) {}
    static func dismantleNSView(_ v: YouTubeHost, coordinator: ()) { YouTubePlayer.shared.undock(v) }
}

// MARK: - The small video window (notch closed)

/// A small floating video right beside the notch, 200×200 (YouTube's minimum
/// player size), with a thin bar under it to open the notch or close YouTube.
/// Nothing is drawn over the video itself. It can be dragged away for a while.
final class MiniVideoWindow {
    let videoView = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
    private let panel: NSPanel
    private static let bar: CGFloat = 20
    private static let size = CGSize(width: 200, height: 200 + bar)

    var isVisible: Bool { panel.isVisible }
    func orderOut(_ sender: Any?) { panel.orderOut(sender) }

    init(onOpen: @escaping () -> Void, onClose: @escaping () -> Void) {
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.isMovableByWindowBackground = true
        p.appearance = NSAppearance(named: .darkAqua)
        panel = p

        let root = NSView(frame: CGRect(origin: .zero, size: Self.size))
        root.wantsLayer = true
        root.layer?.cornerRadius = 12
        root.layer?.masksToBounds = true
        root.layer?.backgroundColor = NSColor(white: 0.07, alpha: 0.96).cgColor
        videoView.frame = CGRect(x: 0, y: Self.bar, width: Self.size.width, height: 200)
        videoView.wantsLayer = true
        videoView.layer?.backgroundColor = NSColor.black.cgColor
        root.addSubview(videoView)
        let open = Self.button("chevron.up", "Open the notch", onOpen)
        open.frame = CGRect(x: Self.size.width - 48, y: 0, width: 24, height: Self.bar)
        let close = Self.button("xmark", "Close YouTube", onClose)
        close.frame = CGRect(x: Self.size.width - 24, y: 0, width: 24, height: Self.bar)
        root.addSubview(open)
        root.addSubview(close)
        p.contentView = root
    }

    func show() {
        guard !panel.isVisible else { return }
        // Right beside the notch, just under the menu bar (where there's no notch:
        // beside the middle of the menu bar).
        if let sc = NSScreen.main {
            let f = sc.frame, top = sc.visibleFrame.maxY - 4
            let x = sc.auxiliaryTopRightArea.map { $0.minX + 8 } ?? (f.midX + 100)
            panel.setFrameOrigin(CGPoint(x: min(x, f.maxX - Self.size.width - 8), y: top - Self.size.height))
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { [panel] ctx in ctx.duration = 0.2; panel.animator().alphaValue = 1 }
    }

    private static func button(_ symbol: String, _ tip: String, _ action: @escaping () -> Void) -> NSButton {
        let b = ClosureButton(action)
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        b.isBordered = false
        b.contentTintColor = NSColor(white: 1, alpha: 0.6)
        b.toolTip = tip
        return b
    }

    private final class ClosureButton: NSButton {
        private let run: () -> Void
        init(_ run: @escaping () -> Void) {
            self.run = run
            super.init(frame: .zero)
            target = self
            action = #selector(fire)
        }
        required init?(coder: NSCoder) { fatalError() }
        @objc private func fire() { run() }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

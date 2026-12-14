import AppKit

/// YouTube and YouTube Music playing in a browser tab (Safari, Chrome, Arc,
/// Brave), driven through each browser's AppleScript.
///
/// With the browser's "Allow JavaScript from Apple Events" switched on, the app
/// reads the page's own player: exact position, playing or paused, and clean
/// title, artist and cover from the page's media session. That makes lyrics,
/// the scrubber and the buttons precise. Without it, it falls back to the tab
/// title and the system media keys.
enum BrowserMusic {
    struct Browser {
        let bundle: String
        let name: String
        let safari: Bool
    }

    struct Tab {
        let browser: Browser
        let window: Int
        let index: Int
        var url: String
        var title: String
        var isMusic: Bool { url.contains("music.youtube.com") }
    }

    struct State {
        var track: Track
        var playing: Bool
        var position: Double?
        var duration: Double?
    }

    private static let browsers = [
        Browser(bundle: "com.apple.Safari", name: "Safari", safari: true),
        Browser(bundle: "com.google.Chrome", name: "Google Chrome", safari: false),
        Browser(bundle: "company.thebrowser.Browser", name: "Arc", safari: false),
        Browser(bundle: "com.brave.Browser", name: "Brave Browser", safari: false),
    ]
    private static let queue = Player.scriptQueue

    /// The tab we are following, and whether its JavaScript answered last time.
    private(set) static var tab: Tab?
    private(set) static var scripting: Bool?

    static var anyRunning: Bool { browsers.contains { running($0) } }
    private static func running(_ b: Browser) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: b.bundle).isEmpty
    }

    // MARK: Reading

    /// The YouTube tab's current state, or nil when no YouTube tab is open.
    static func poll(completion: @escaping (State?) -> Void) {
        queue.async {
            var t = tab
            if t == nil || !running(t!.browser) { t = findTab() }
            var state: State?
            if let current = t {
                if let s = readPlayer(current) {
                    state = s
                    scripting = true
                } else if let fresh = findTab(), let s = readPlayer(fresh) {
                    t = fresh // tabs moved
                    state = s
                    scripting = true
                } else if let fresh = findTab() {
                    t = fresh
                    scripting = false
                    state = State(track: parse(title: fresh.title, url: fresh.url), playing: true, position: nil, duration: nil)
                } else {
                    t = nil
                }
            }
            tab = t
            DispatchQueue.main.async { completion(state) }
        }
    }

    private static func run(_ b: Browser, _ body: String) -> String? {
        var error: NSDictionary?
        let r = NSAppleScript(source: "tell application \"\(b.name)\"\n\(body)\nend tell")?.executeAndReturnError(&error)
        return error == nil ? r?.stringValue : nil
    }

    private static func findTab() -> Tab? {
        var found: [Tab] = []
        for b in browsers where running(b) {
            let title = b.safari ? "name" : "title"
            let body = """
            set out to ""
            repeat with wi from 1 to count of windows
                repeat with ti from 1 to count of tabs of window wi
                    try
                        set u to URL of tab ti of window wi
                        if u contains "youtube.com/watch" or u contains "music.youtube.com" then
                            set out to out & wi & "‖" & ti & "‖" & u & "‖" & (\(title) of tab ti of window wi) & "¶"
                        end if
                    end try
                end repeat
            end repeat
            return out
            """
            for row in (run(b, body) ?? "").components(separatedBy: "¶") {
                let p = row.components(separatedBy: "‖")
                guard p.count >= 4, let w = Int(p[0]), let i = Int(p[1]) else { continue }
                found.append(Tab(browser: b, window: w, index: i, url: p[2], title: p[3...].joined(separator: "‖")))
            }
        }
        // Prefer YouTube Music, then a video page.
        return found.first { $0.isMusic && $0.url.contains("watch") } ?? found.first { $0.url.contains("watch") } ?? found.first
    }

    private static func js(_ tab: Tab, _ code: String) -> String? {
        let target = "tab \(tab.index) of window \(tab.window)"
        let body = tab.browser.safari ? "do JavaScript \"\(code)\" in \(target)" : "execute \(target) javascript \"\(code)\""
        return run(tab.browser, body)
    }

    private static let readJS = "(function(){var v=document.querySelector('video');var m=navigator.mediaSession&&navigator.mediaSession.metadata;var a='';if(m&&m.artwork&&m.artwork.length){a=m.artwork[m.artwork.length-1].src}return JSON.stringify({t:m?m.title:document.title,r:m?m.artist:'',a:a,c:v?v.currentTime:0,d:v?v.duration:0,p:v?!v.paused:false,u:location.href})})()"

    private static func readPlayer(_ tab: Tab) -> State? {
        guard let out = js(tab, readJS), let data = out.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let url = o["u"] as? String ?? tab.url
        var title = o["t"] as? String ?? tab.title
        var artist = o["r"] as? String ?? ""
        if !url.contains("music.youtube.com") || artist.isEmpty {
            // A YouTube video: "Artist - Song (Official Video)" by "ArtistVEVO".
            let parsed = parse(title: title, url: url)
            title = parsed.title
            if !parsed.artist.isEmpty { artist = parsed.artist }
            artist = artist.replacingOccurrences(of: "VEVO", with: "").replacingOccurrences(of: " - Topic", with: "")
        }
        let duration = (o["d"] as? Double).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let art = (o["a"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) } ?? thumbnail(url)
        let track = Track(app: "YouTube", title: title, artist: artist, duration: duration ?? 0, artURL: art)
        return State(track: track, playing: o["p"] as? Bool ?? false, position: o["c"] as? Double, duration: duration)
    }

    // MARK: Controls

    /// Play/pause, skip and seek in the followed tab. Falls back to media keys
    /// when the page can't be scripted.
    static func send(_ cmd: PlayerCommand, done: @escaping () -> Void) {
        queue.async {
            var ok = false
            if let t = tab, scripting == true {
                let code: String?
                switch cmd {
                case .playPause: code = "(function(){var v=document.querySelector('video');if(v){v.paused?v.play():v.pause()}})()"
                case .next: code = "(function(){var b=document.querySelector('ytmusic-player-bar .next-button, .ytp-next-button');if(b)b.click()})()"
                case .previous: code = "(function(){var b=document.querySelector('ytmusic-player-bar .previous-button');var v=document.querySelector('video');if(b){b.click()}else if(v){v.currentTime=0}})()"
                case let .seek(s): code = "(function(){var v=document.querySelector('video');if(v)v.currentTime=\(String(format: "%.2f", s))})()"
                default: code = nil
                }
                if let code { ok = js(t, code) != nil }
            }
            if !ok {
                switch cmd {
                case .playPause: MediaKey.press(MediaKey.play)
                case .next: MediaKey.press(MediaKey.next)
                case .previous: MediaKey.press(MediaKey.previous)
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: done)
        }
    }

    /// Plays a video in the YouTube tab we follow, without bringing the browser
    /// forward; with no such tab, opens it in the default browser in the background.
    /// A real YouTube video ID: 11 letters, digits, "-" or "_". Anything else is
    /// refused before it can reach AppleScript, JavaScript or a URL.
    static func isVideoID(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    static func play(videoID: String) {
        guard isVideoID(videoID) else { Diag.log("youtube: refused odd video id"); return }
        queue.async {
            let t = tab ?? findTab()
            let base = (t?.isMusic ?? false) ? "https://music.youtube.com/watch?v=" : "https://www.youtube.com/watch?v="
            let url = base + videoID
            if let t, run(t.browser, "set URL of tab \(t.index) of window \(t.window) to \"\(url)\"") != nil { return }
            DispatchQueue.main.async {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                if let u = URL(string: url) { NSWorkspace.shared.open(u, configuration: config) }
            }
        }
    }

    // MARK: Search

    /// Search in the notch needs your own YouTube Data API key: YouTube's rules
    /// allow searching only through its official API.
    static var hasKey: Bool { !Settings.shared.youTubeAPIKey.isEmpty }

    /// YouTube's official search (only videos that can play in the notch); empty without a key.
    static func search(_ query: String) async -> [SearchResult] {
        let key = Settings.shared.youTubeAPIKey
        guard !key.isEmpty else { return [] }
        return await apiSearch(query, key: key) ?? []
    }

    /// No key: YouTube's own results page, in your browser (in the background where it can).
    static func openSearch(_ query: String) {
        var c = URLComponents(string: "https://www.youtube.com/results")!
        c.queryItems = [.init(name: "search_query", value: query)]
        guard let url = c.url else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open(url, configuration: config)
    }

    /// YouTube Data API v3: search.list (100 units) + videos.list for lengths (1 unit).
    /// A free key's 10,000 daily units cover about 100 searches.
    private static func apiSearch(_ query: String, key: String) async -> [SearchResult]? {
        var c = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")!
        c.queryItems = [.init(name: "part", value: "snippet"), .init(name: "type", value: "video"),
                        .init(name: "videoEmbeddable", value: "true"), .init(name: "videoCategoryId", value: "10"),
                        .init(name: "maxResults", value: "10"), .init(name: "q", value: query), .init(name: "key", value: key)]
        guard let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: c.url!, timeoutInterval: 8)) else { return nil }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let items = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["items"] as? [[String: Any]] else {
            Diag.log("youtube api search: HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0), using the results page")
            return nil
        }
        var out: [SearchResult] = items.compactMap { it in
            guard let id = (it["id"] as? [String: Any])?["videoId"] as? String, isVideoID(id),
                  let sn = it["snippet"] as? [String: Any] else { return nil }
            return SearchResult(id: id, title: unescape(sn["title"] as? String ?? ""), artist: unescape(sn["channelTitle"] as? String ?? ""),
                                kind: .youtube, detail: "", art: thumbnail(videoID: id), link: nil)
        }
        // Lengths (the notch shows them, and the queue uses them).
        var v = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos")!
        v.queryItems = [.init(name: "part", value: "contentDetails"), .init(name: "id", value: out.map(\.id).joined(separator: ",")),
                        .init(name: "key", value: key)]
        if !out.isEmpty, let (d2, _) = try? await URLSession.shared.data(for: URLRequest(url: v.url!, timeoutInterval: 8)),
           let vids = (try? JSONSerialization.jsonObject(with: d2) as? [String: Any])?["items"] as? [[String: Any]] {
            var lengths: [String: String] = [:]
            for x in vids {
                if let id = x["id"] as? String, let iso = (x["contentDetails"] as? [String: Any])?["duration"] as? String {
                    lengths[id] = clock(iso8601: iso)
                }
            }
            out = out.map { r in
                SearchResult(id: r.id, title: r.title, artist: r.artist, kind: .youtube, detail: lengths[r.id] ?? "", art: r.art, link: nil)
            }
        }
        return out
    }

    /// "PT3M45S" → "3:45", "PT1H2M3S" → "1:02:03".
    static func clock(iso8601 s: String) -> String {
        var h = 0, m = 0, sec = 0, num = 0
        for ch in s {
            if let d = ch.wholeNumberValue { num = num * 10 + d; continue }
            switch ch { case "H": h = num; case "M": m = num; case "S": sec = num; default: break }
            num = 0
        }
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
    }

    // MARK: Titles

    private static func thumbnail(_ url: String) -> URL? {
        URLComponents(string: url)?.queryItems?.first(where: { $0.name == "v" })?.value.flatMap { thumbnail(videoID: $0) }
    }

    static func thumbnail(videoID: String) -> URL? {
        URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
    }

    /// "(3) Artist - Song (Official Video) - YouTube" → Song / Artist.
    static func parse(title raw: String, url: String) -> Track {
        var t = raw
        t = t.replacingOccurrences(of: #"^\(\d+\)\s*"#, with: "", options: .regularExpression)
        for suffix in [" - YouTube Music", " - YouTube"] where t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)) }
        t = t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(official|video|audio|lyric|visuali[sz]er|mv|hd|4k|remaster)[^\)\]]*[\)\]]"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        // Indian-style titles: "Song - Full Song | Movie | Singer | Actors". Keep the song part.
        if let bar = t.range(of: " | ") { t = String(t[..<bar.lowerBound]) }
        t = t.replacingOccurrences(of: #"\b(full (song|video|audio)|lyrical( video)?|video song|audio song|lyrics?)\b"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " -|:–—"))
        var title = t.trimmingCharacters(in: .whitespaces), artist = ""
        if let r = t.range(of: " • ") {
            title = String(t[..<r.lowerBound]); artist = String(t[r.upperBound...])
        } else if let r = t.range(of: " - ") {
            artist = String(t[..<r.lowerBound]); title = String(t[r.upperBound...])
        }
        return Track(app: "YouTube", title: title.trimmingCharacters(in: .whitespaces),
                     artist: artist.trimmingCharacters(in: .whitespaces), duration: 0, artURL: thumbnail(url))
    }
}

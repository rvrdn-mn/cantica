import AppKit

struct SearchResult: Identifiable, Hashable {
    enum Kind: Hashable { case library, appleMusic, youtube, spotify }
    let id: String      // Music persistent ID, Apple Music ID or YouTube video ID
    let title: String
    let artist: String
    var kind: Kind = .library
    var detail = ""     // e.g. "In your library", a duration
    var art: URL?
    var link: URL?      // where to open it, for catalogue results
}

enum PlayerCommand {
    case playPause, next, previous, pause
    case seek(Double)
    case playTrack(String)    // Music persistent ID
    case playPlaylist(String) // Music playlist name
    case searchSpotify(String)
    case setVolume(Int)
    case toggleShuffle, cycleRepeat, toggleLove
    case playPlaylistInOrder(String), shufflePlaylist(String)
    case playInPlaylist(String, String) // playlist name, track persistent ID
    case playSpotify(String, String?)   // track URI, playlist URI to carry on with

    var isNext: Bool { if case .next = self { return true } else { return false } }
}

struct PlayerExtras: Equatable {
    var volume = 50
    var shuffle = false
    var repeatMode = "off" // off, one, all
    var loved: Bool?       // nil when the player has no such thing
}

/// Remote control for Spotify and Music over Apple Events. Everything runs on
/// one background queue, so a slow player never stalls the UI.
enum Player {
    /// AppleScript isn't safe to run on two threads at once, so every script
    /// (player commands, now-playing queries, browser tabs) goes through here.
    static let scriptQueue = DispatchQueue(label: "cantica.applescript", qos: .userInitiated)
    private static let queue = Player.scriptQueue

    @discardableResult
    private static func run(_ app: String, _ body: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: "tell application \"\(app)\"\n\(body)\nend tell")?.executeAndReturnError(&error)
        if let error {
            let what = "\(app) script failed: \(error[NSAppleScript.errorNumber] ?? "") \(error[NSAppleScript.errorMessage] ?? "")"
            NSLog("Cantica: \(what)")
            // Also in Cantica.log (a player refusing commands was invisible there), once a
            // minute per distinct error and script so polling can't flood it. Script queue only.
            let key = what + "|" + (body.split(separator: "\n").first.map(String.init) ?? "")
            if Date().timeIntervalSince(lastFailLogged[key] ?? .distantPast) > 60 {
                lastFailLogged[key] = Date()
                Diag.log("\(what) (\(body.split(separator: "\n").first.map { String($0.prefix(80)) } ?? ""))")
            }
            return nil
        }
        return result
    }
    private static var lastFailLogged: [String: Date] = [:] // scriptQueue only

    /// "tell application" launches a player that isn't open; never do that by surprise.
    static func bundleID(_ app: String) -> String { app == "Spotify" ? "com.spotify.client" : "com.apple.Music" }

    /// Installed at all (Music can be removed; many people only have Spotify).
    static func isInstalled(_ app: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID(app)) != nil
    }

    /// ▶︎ with nothing playing: carry on in that app, opening it hidden if needed (never in front).
    static func resume(_ app: String) {
        lastCommandAt = Date()
        let body = app == "Music" ? "if player state is stopped then\nplay library playlist 1\nelse\nplay\nend if" : "play"
        if isRunning(app) { queue.async { _ = run(app, body) }; return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID(app)) else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        cfg.hides = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in
            queue.asyncAfter(deadline: .now() + 2.5) { _ = run(app, body) }
        }
    }

    static func isRunning(_ app: String) -> Bool {
        let id = app == "Spotify" ? "com.spotify.client" : "com.apple.Music"
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Set in demo mode: commands go to the made-up player instead.
    static var demoHandler: ((PlayerCommand) -> Void)?

    /// When the notch last told a player to do something (QueueHandoff.isUserSkip
    /// ignores the song changes that follow it).
    static var lastCommandAt = Date.distantPast // main thread only

    static func send(_ command: PlayerCommand, app: String, then done: @escaping () -> Void = {}) {
        lastCommandAt = Date()
        if app == "Demo", let h = demoHandler { h(command); done(); return }
        if app == "YouTube" { // a browser tab
            BrowserMusic.send(command, done: done)
            return
        }
        if case let .searchSpotify(q) = command {
            let term = q.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
            if let url = URL(string: "spotify:search:" + term) { NSWorkspace.shared.open(url) }
            return
        }
        // Not installed: never let macOS ask "Where is Music?".
        guard app == "Music" || app == "Spotify" ? isInstalled(app) : true else { DispatchQueue.main.async(execute: done); return }
        switch command {
        case .playTrack, .playPlaylist, .playSpotify: break // the user chose something to play: opening the app is expected
        default:
            guard isRunning(app) else { DispatchQueue.main.async(execute: done); return }
        }
        queue.async {
            switch command {
            case .playPause: run(app, "playpause")
            case .pause: run(app, "pause")
            case .next: run(app, "next track")
            case .previous: run(app, "previous track")
            case let .seek(t): run(app, "set player position to \(String(format: "%.2f", max(0, t)))")
            case let .playTrack(id): run("Music", "play (first track of library playlist 1 whose persistent ID is \(quote(id)))")
            case let .playPlaylist(name): run("Music", "play (first playlist whose name is \(quote(name)))")
            case let .playPlaylistInOrder(name):
                run("Music", "set shuffle enabled to false\nplay (first playlist whose name is \(quote(name)))")
            case let .shufflePlaylist(name):
                run("Music", "set shuffle enabled to true\nplay (first playlist whose name is \(quote(name)))")
            case let .playSpotify(uri, context):
                let ctx = context.map { " in context \(quote($0))" } ?? ""
                run("Spotify", "play track \(quote(uri))\(ctx)")
            case let .playInPlaylist(name, id):
                run("Music", "play (first track of (first playlist whose name is \(quote(name))) whose persistent ID is \(quote(id)))")
            case .searchSpotify: break
            case let .setVolume(v): run(app, "set sound volume to \(min(100, max(0, v)))")
            case .toggleShuffle:
                run(app, app == "Spotify" ? "set shuffling to not shuffling" : "set shuffle enabled to not shuffle enabled")
            case .cycleRepeat:
                if app == "Spotify" {
                    run(app, "set repeating to not repeating")
                } else {
                    run(app, """
                    if song repeat is off then
                        set song repeat to all
                    else if song repeat is all then
                        set song repeat to one
                    else
                        set song repeat to off
                    end if
                    """)
                }
            case .toggleLove:
                // Newer Music calls it "favorited", older "loved"; separate scripts so one
                // unknown word can't break the other.
                if run(app, "set favorited of current track to not (favorited of current track)") == nil {
                    run(app, "set loved of current track to not (loved of current track)")
                }
            }
            DispatchQueue.main.async {
                lastCommandAt = Date() // again once done: the queue of scripts may have been slow
                done()
            }
        }
    }

    /// Volume, shuffle, repeat and love state, for the player panel.
    static func extras(app: String, completion: @escaping (PlayerExtras?) -> Void) {
        if app == "Demo" { completion(PlayerExtras(volume: 60, shuffle: false, repeatMode: "off", loved: false)); return }
        guard app == "Music" || app == "Spotify", isRunning(app) else { completion(nil); return }
        queue.async {
            let body = app == "Spotify" ? """
            return ((sound volume) as string) & "‖" & ((shuffling) as string) & "‖" & ((repeating) as string) & "‖-"
            """ : """
            return ((sound volume) as string) & "‖" & ((shuffle enabled) as string) & "‖" & ((song repeat) as string) & "‖"
            """
            var extras: PlayerExtras?
            var lv = "-"
            if app == "Music" {
                lv = run(app, "return (favorited of current track) as string")?.stringValue
                    ?? run(app, "return (loved of current track) as string")?.stringValue ?? "-"
            }
            if let out = run(app, body)?.stringValue.map({ app == "Music" ? $0 + lv : $0 }) {
                let p = out.components(separatedBy: "‖")
                if p.count == 4 {
                    var e = PlayerExtras()
                    e.volume = Int(p[0]) ?? 50
                    e.shuffle = p[1] == "true"
                    let r = p[2].lowercased()
                    e.repeatMode = r == "true" ? "all" : (r == "false" ? "off" : (["off", "one", "all"].contains(r) ? r : "off"))
                    e.loved = p[3] == "-" ? nil : p[3] == "true"
                    extras = e
                }
            }
            DispatchQueue.main.async { completion(extras) }
        }
    }

    /// Songs in the Music library matching `query` (Music only).
    static func search(_ query: String, completion: @escaping ([SearchResult]) -> Void) {
        guard isRunning("Music") else { completion([]); return }
        queue.async {
            let body = """
            set out to ""
            try
                set found to search library playlist 1 for \(quote(query))
                set n to count of found
                if n > 8 then set n to 8
                repeat with i from 1 to n
                    set t to item i of found
                    set out to out & (persistent ID of t) & "‖" & (name of t) & "‖" & (artist of t) & "¶"
                end repeat
            end try
            return out
            """
            let rows = (run("Music", body)?.stringValue ?? "").components(separatedBy: "¶")
            let results = rows.compactMap { row -> SearchResult? in
                let p = row.components(separatedBy: "‖")
                guard p.count == 3, !p[0].isEmpty else { return nil }
                return SearchResult(id: p[0], title: p[1], artist: p[2], kind: .library, detail: "In your library")
            }
            DispatchQueue.main.async { completion(results) }
        }
    }

    /// A song already in your library with this title and artist, if any (opens Music).
    static func libraryMatch(title: String, artist: String, completion: @escaping (String?) -> Void) {
        queue.async {
            let body = """
            try
                set found to (search library playlist 1 for \(quote(title)) only songs)
                repeat with t in found
                    if (name of t) is \(quote(title)) and (artist of t) contains \(quote(artist)) then return persistent ID of t
                end repeat
            end try
            return ""
            """
            let id = run("Music", body)?.stringValue ?? ""
            DispatchQueue.main.async { completion(id.isEmpty ? nil : id) }
        }
    }

    /// Nudges Music to fetch library changes now (File > Library > Update Cloud
    /// Library) instead of waiting for its own schedule. Needs Accessibility;
    /// quietly does nothing if the menu isn't there.
    static func updateCloudLibrary() {
        // Pressed through Accessibility directly, on its own queue: going through
        // System Events could wait on a permission prompt and stall every other
        // script (now playing, lyrics timing) behind it.
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").first,
              AXIsProcessTrusted() else { return }
        DispatchQueue.global(qos: .utility).async {
            func kids(_ e: AXUIElement) -> [AXUIElement] {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &v)
                return v as? [AXUIElement] ?? []
            }
            func title(_ e: AXUIElement) -> String {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &v)
                return v as? String ?? ""
            }
            func find(_ e: AXUIElement, _ name: String, depth: Int) -> AXUIElement? {
                for k in kids(e) {
                    if title(k) == name { return k }
                    if depth > 0, let f = find(k, name, depth: depth - 1) { return f }
                }
                return nil
            }
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 1)
            var bar: CFTypeRef?
            AXUIElementCopyAttributeValue(ax, kAXMenuBarAttribute as CFString, &bar)
            guard let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return }
            if let item = find(bar as! AXUIElement, "Update Cloud Library", depth: 5) {
                AXUIElementPerformAction(item, kAXPressAction as CFString)
                Diag.log("asked Music to update its cloud library")
            } else {
                Diag.log("Update Cloud Library menu item not found")
            }
        }
    }

    /// The playlist older versions saved new catalogue songs to; still played from if you have it.
    static let notchSearchesName = "Notch Searches"

    /// A song in "Notch Searches", if it's there.
    static func notchSearchTrack(title: String, completion: @escaping (String?) -> Void) {
        queue.async {
            let body = """
            try
                set p to (first user playlist whose name is \(quote(notchSearchesName)))
                set found to (every track of p whose name is \(quote(title)))
                if (count of found) > 0 then return persistent ID of (last item of found)
            end try
            return ""
            """
            let id = run("Music", body)?.stringValue ?? ""
            DispatchQueue.main.async { completion(id.isEmpty ? nil : id) }
        }
    }

    /// Apple Music's most-played songs in your country (Apple's public chart feed; no key).
    static func topSongs(kind: SearchResult.Kind = .appleMusic, country: String? = nil) async -> [SearchResult] {
        let cc = country ?? (Locale.current.region?.identifier ?? "us").lowercased()
        // Apple's feed can take 30 s+ when its cache is cold: two short tries, then the last copy that worked.
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cantica/top-\(cc).json")
        func parse(_ data: Data?) -> [[String: Any]]? {
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let r = (json["feed"] as? [String: Any])?["results"] as? [[String: Any]], !r.isEmpty else { return nil }
            return r
        }
        var found: [[String: Any]]?
        if let url = URL(string: "https://rss.marketingtools.apple.com/api/v2/\(cc)/music/most-played/50/songs.json") {
            for _ in 0..<2 where found == nil {
                var req = URLRequest(url: url)
                req.timeoutInterval = 12
                if let data = try? await URLSession.shared.data(for: req).0, let r = parse(data) {
                    found = r
                    try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: cache)
                }
            }
        }
        if found == nil { Diag.log("top songs \(cc): feed didn't answer, using the saved copy") }
        guard let items = found ?? parse(try? Data(contentsOf: cache)) else { return [] }
        return items.compactMap { i in
            guard let id = i["id"] as? String, let name = i["name"] as? String else { return nil }
            let art = (i["artworkUrl100"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "200x200")) }
            let link = (i["url"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "https://", with: "music://")) }
            return SearchResult(id: id, title: name, artist: i["artistName"] as? String ?? "", kind: kind, art: art, link: link)
        }
    }

    /// Songs to play after this one: a mix of artists (at most 2 songs each),
    /// from Apple's public search and charts (no key, no account). For YouTube
    /// and Spotify they're found by name in that app when picked.
    static func suggestions(after track: Track, kind: SearchResult.Kind, videoID: String? = nil) async -> [SearchResult] {
        let artist = track.artist.components(separatedBy: CharacterSet(charactersIn: ",&")).first?
            .trimmingCharacters(in: .whitespaces) ?? track.artist
        let catKind: SearchResult.Kind = kind == .youtube ? .appleMusic : kind
        var out = await catalog(artist, kind: catKind).filter { $0.title.lowercased() != track.title.lowercased() }.prefix(4)
        out += await topSongs(kind: catKind).prefix(12)
        let list = mix(out.filter { $0.title.lowercased() != track.title.lowercased() }, max: 2)
        guard kind == .youtube else { return list }
        return list.map { SearchResult(id: SavedSongs.lookupID(title: $0.title, artist: $0.artist), title: $0.title, artist: $0.artist,
                                       kind: .youtube, detail: $0.detail, art: $0.art, link: nil) }
    }

    /// Keeps the order but allows at most `max` songs per artist (and no repeats).
    private static func mix(_ items: [SearchResult], max: Int) -> [SearchResult] {
        var per: [String: Int] = [:], seen = Set<String>()
        return items.filter { r in
            let a = r.artist.lowercased(), key = "\(r.title.lowercased())|\(a)"
            guard seen.insert(r.id).inserted, seen.insert(key).inserted, per[a, default: 0] < max else { return false }
            per[a, default: 0] += 1
            return true
        }
    }

    /// Songs from the whole Apple Music catalogue (Apple's public search; no key).
    static func catalog(_ query: String, kind: SearchResult.Kind = .appleMusic) async -> [SearchResult] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: query), .init(name: "entity", value: "song"), .init(name: "limit", value: "12"),
                        .init(name: "country", value: Locale.current.region?.identifier ?? "US")]
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["results"] as? [[String: Any]] else { return [] }
        return items.compactMap { i in
            guard let id = i["trackId"] as? Int, let name = i["trackName"] as? String else { return nil }
            let artist = i["artistName"] as? String ?? ""
            let ms = i["trackTimeMillis"] as? Double ?? 0
            let link = (i["trackViewUrl"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "https://", with: "music://")) }
            let art = (i["artworkUrl100"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "100x100", with: "200x200")) }
            return SearchResult(id: String(id), title: name, artist: artist, kind: kind,
                                detail: ms > 0 ? timeString(ms / 1000) : "", art: art, link: link)
        }
    }

    /// The songs in one of your playlists.
    static func playlistTracks(_ name: String, completion: @escaping ([SearchResult]) -> Void) {
        guard isRunning("Music") else { completion([]); return }
        queue.async {
            let body = """
            set out to ""
            try
                set ts to tracks of (first playlist whose name is \(quote(name)))
                set n to count of ts
                if n > 150 then set n to 150
                repeat with i from 1 to n
                    set t to item i of ts
                    set out to out & (persistent ID of t) & "‖" & (name of t) & "‖" & (artist of t) & "¶"
                end repeat
            end try
            return out
            """
            let rows = (run("Music", body)?.stringValue ?? "").components(separatedBy: "¶")
            let list = rows.compactMap { row -> SearchResult? in
                let p = row.components(separatedBy: "‖")
                guard p.count == 3, !p[0].isEmpty else { return nil }
                return SearchResult(id: p[0], title: p[1], artist: p[2])
            }
            DispatchQueue.main.async { completion(list) }
        }
    }

    /// The user's own playlists in Music.
    /// The Spotify URI of what Spotify is playing ("spotify:track:…").
    static func spotifyCurrentURI(completion: @escaping (String?) -> Void) {
        guard isRunning("Spotify") else { completion(nil); return }
        queue.async {
            let id = run("Spotify", "return id of current track")?.stringValue
            DispatchQueue.main.async { completion(id?.hasPrefix("spotify:track:") == true ? id : nil) }
        }
    }

    /// Music's ID for the song it's playing (so a saved song plays again from the library).
    static func musicCurrentID(completion: @escaping (String?) -> Void) {
        guard isRunning("Music") else { completion(nil); return }
        queue.async {
            let id = run("Music", "return persistent ID of current track")?.stringValue
            DispatchQueue.main.async { completion(id?.isEmpty == false ? id : nil) }
        }
    }

    /// Your own (non-smart) playlists, which a song can be added to.
    static func editablePlaylists(completion: @escaping ([String]) -> Void) {
        guard isRunning("Music") else { completion([]); return }
        queue.async {
            let body = """
            set out to ""
            try
                repeat with p in (every user playlist whose special kind is none and smart is false)
                    set out to out & (name of p) & "¶"
                end repeat
            end try
            return out
            """
            let names = (run("Music", body)?.stringValue ?? "").components(separatedBy: "¶").filter { !$0.isEmpty }
            DispatchQueue.main.async { completion(names) }
        }
    }

    /// Adds the song playing in Music to a playlist (making it first if asked).
    static func addCurrentTrack(to playlist: String, create: Bool, completion: @escaping (Bool) -> Void) {
        queue.async {
            let make = create ? "make new user playlist with properties {name:\(quote(playlist))}\n" : ""
            let ok = run("Music", make + "duplicate current track to (first user playlist whose name is \(quote(playlist)))") != nil
            DispatchQueue.main.async { completion(ok) }
        }
    }

    static func playlists(completion: @escaping ([String]) -> Void) {
        guard isRunning("Music") else { completion([]); return } // never launches Music just to list them
        queue.async {
            let body = """
            set out to ""
            try
                repeat with p in (every user playlist whose special kind is none)
                    set out to out & (name of p) & "¶"
                end repeat
            end try
            return out
            """
            let names = (run("Music", body)?.stringValue ?? "").components(separatedBy: "¶").filter { !$0.isEmpty }
            DispatchQueue.main.async { completion(Array(names.prefix(60))) }
        }
    }

    private static var artCache: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cantica/art", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cacheFile(_ t: Track) -> URL {
        let key = "\(t.app)|\(t.artist)|\(t.title)".lowercased()
        let safe = String(key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" }.prefix(120))
        return artCache.appendingPathComponent(safe + ".jpg")
    }

    private static func store(_ image: NSImage, for t: Track) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { return }
        try? jpg.write(to: cacheFile(t), options: .atomic)
    }

    /// Cover art: disk cache, then the player itself, then the iTunes Search API.
    static func artwork(for track: Track, completion: @escaping (NSImage?) -> Void) {
        if track.app == "Demo" { completion(Demo.artwork(for: track)); return }
        let done: (NSImage?) -> Void = { img in
            if let img { DispatchQueue.global(qos: .utility).async { store(img, for: track) } }
            completion(img)
        }
        queue.async {
            if let cached = NSImage(contentsOf: cacheFile(track)) {
                DispatchQueue.main.async { completion(cached) }
                return
            }
            var image: NSImage?
            var remote: URL? = track.artURL
            if track.app == "Music" && isRunning("Music") {
                let body = "try\nreturn raw data of artwork 1 of current track\nend try\nreturn \"\""
                if let d = run("Music", body)?.data, d.count > 256 { image = NSImage(data: d) }
            } else if track.app == "Spotify", isRunning("Spotify"), let s = run("Spotify", "return artwork url of current track")?.stringValue {
                remote = URL(string: s)
            }
            if let image { DispatchQueue.main.async { done(image) }; return }
            Task {
                var img: NSImage?
                if let remote { img = await download(remote) }
                if img == nil { img = await itunesArtwork(track) }
                let found = img
                await MainActor.run { done(found) }
            }
        }
    }

    private static func download(_ url: URL) async -> NSImage? {
        if url.isFileURL { return NSImage(contentsOf: url) }
        guard let (data, resp) = try? await URLSession.shared.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return NSImage(data: data)
    }

    private static func itunesArtwork(_ track: Track) async -> NSImage? {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: "\(track.artist) \(track.title)"),
                        .init(name: "entity", value: "song"), .init(name: "limit", value: "1")]
        guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first,
              let small = first["artworkUrl100"] as? String,
              let big = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")) else { return nil }
        return await download(big)
    }
}

/// Picks a few vivid colours from cover art, for the "From album art" theme.
enum Palette {
    static func colors(from image: NSImage) -> [NSColor]? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = 24, h = 24
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var bins = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
        for i in 0..<(w * h) {
            let r = CGFloat(px[i * 4]) / 255, g = CGFloat(px[i * 4 + 1]) / 255, b = CGFloat(px[i * 4 + 2]) / 255
            var hue: CGFloat = 0, sat: CGFloat = 0, val: CGFloat = 0
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1).getHue(&hue, saturation: &sat, brightness: &val, alpha: nil)
            guard sat > 0.22, val > 0.22 else { continue }
            let k = min(11, Int(hue * 12)), wt = sat * val
            bins[k].weight += wt
            bins[k].r += r * wt; bins[k].g += g * wt; bins[k].b += b * wt
        }
        let top = bins.filter { $0.weight > 0.8 }.sorted { $0.weight > $1.weight }.prefix(3)
        guard !top.isEmpty else { return nil } // black-and-white cover
        var out: [NSColor] = top.map { b in
            let c = NSColor(srgbRed: b.r / b.weight, green: b.g / b.weight, blue: b.b / b.weight, alpha: 1)
            var hue: CGFloat = 0, sat: CGFloat = 0, val: CGFloat = 0
            c.getHue(&hue, saturation: &sat, brightness: &val, alpha: nil)
            // Glow-friendly: bright, and rich but not garish.
            return NSColor(hue: hue, saturation: min(0.8, max(0.45, sat)), brightness: max(0.88, val), alpha: 1)
        }
        while out.count < 3 { out.append(out[0].blended(withFraction: 0.35 * CGFloat(out.count), of: .white) ?? out[0]) }
        return [out[0], out[1], out[2], out[0].blended(withFraction: 0.3, of: .white) ?? out[0]]
    }
}

/// System media keys (play/pause, next, previous). Whichever app macOS
/// considers "now playing" receives them, which is how browser tabs are driven.
/// Posting them may need the Accessibility permission.
enum MediaKey {
    static let play: Int32 = 16     // NX_KEYTYPE_PLAY
    static let next: Int32 = 17     // NX_KEYTYPE_NEXT
    static let previous: Int32 = 18 // NX_KEYTYPE_PREVIOUS

    /// `own`: marked as this app's, so the notch's own Next-key tap lets it through
    /// (the self-test posts an unmarked one, like a real key press).
    static func press(_ key: Int32, own: Bool = true) {
        // Posting keys needs Accessibility; ask once (the system shows its own prompt).
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(opts) else { return }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | ((down ? 0xa : 0xb) << 8))
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            guard let cg = e?.cgEvent else { continue }
            if own { cg.setIntegerValueField(.eventSourceUserData, value: MediaKeyTap.ownMark) }
            cg.post(tap: .cghidEventTap)
        }
    }
}

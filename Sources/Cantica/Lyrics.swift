import Foundation

struct LyricWord: Equatable {
    let text: String
    let time: Double
}

struct LyricLine: Equatable {
    let time: Double
    let end: Double
    let text: String
    let words: [LyricWord]
}

enum Lyrics {
    /// Parses LRC (plain or with <mm:ss.xx> word tags).
    static func parse(_ lrc: String) -> [LyricLine] {
        let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#)
        let wordTag = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)>"#)
        func secs(_ m: String, _ s: String) -> Double {
            (Double(m) ?? 0) * 60 + (Double(s.replacingOccurrences(of: ":", with: ".")) ?? 0)
        }
        var raw: [(Double, String)] = []
        for line in lrc.components(separatedBy: .newlines) {
            let ns = line as NSString
            let matches = stamp.matches(in: line, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let body = stamp.stringByReplacingMatches(in: line, range: NSRange(location: 0, length: ns.length), withTemplate: "")
            for m in matches {
                raw.append((secs(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))), body))
            }
        }
        raw.sort { $0.0 < $1.0 }

        var out: [LyricLine] = []
        for (i, (t, body)) in raw.enumerated() {
            let bns = body as NSString
            let text = wordTag.stringByReplacingMatches(in: body, range: NSRange(location: 0, length: bns.length), withTemplate: "")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !text.isEmpty else { continue }
            let next = i + 1 < raw.count ? raw[i + 1].0 : nil

            var words: [LyricWord] = []
            let tags = wordTag.matches(in: body, range: NSRange(location: 0, length: bns.length))
            if !tags.isEmpty {
                for (k, m) in tags.enumerated() {
                    let start = m.range.upperBound
                    let stop = k + 1 < tags.count ? tags[k + 1].range.location : bns.length
                    let chunk = bns.substring(with: NSRange(location: start, length: stop - start))
                    let tt = secs(bns.substring(with: m.range(at: 1)), bns.substring(with: m.range(at: 2)))
                    for (j, w) in chunk.split(whereSeparator: \.isWhitespace).enumerated() {
                        words.append(LyricWord(text: String(w), time: tt + Double(j) * 0.12))
                    }
                }
            }
            if words.isEmpty {
                // Spread words across the line, weighted by length.
                let ws = text.split(separator: " ").map(String.init)
                var span = 0.36 * Double(ws.count) + 1.2
                if let next { span = min(next - t, span) }
                let sung = max(0.6, span * 0.82)
                let weights = ws.map { 1.4 + Double($0.filter { $0.isLetter || $0.isNumber }.count) }
                let total = weights.reduce(0, +)
                var acc = 0.0
                for (k, w) in ws.enumerated() {
                    words.append(LyricWord(text: w, time: t + acc / total * sung))
                    acc += weights[k]
                }
            }
            let end = next.map { min($0, t + 12) } ?? (words.last!.time + 2.5)
            out.append(LyricLine(time: t, end: end, text: text, words: words))
        }
        return out
    }

    /// Index of the line being sung at `t`, or nil during gaps.
    static func lineIndex(_ lines: [LyricLine], at t: Double) -> Int? {
        var lo = 0, hi = lines.count - 1, idx = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= t { idx = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard idx >= 0, t <= lines[idx].end + 0.4 else { return nil }
        return idx
    }

    private static var cacheDir: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cantica/lyrics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cacheKey(_ t: Track) -> String {
        let s = "\(t.artist.lowercased())|\(t.title.lowercased())"
        return String(s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" }.prefix(120))
    }

    /// Synced lyrics from LRCLIB (free, open database), cached on disk.
    /// Returns an empty array when the song has no synced lyrics.
    static func fetch(for track: Track) async -> [LyricLine] {
        if track.app == "Demo" { return Demo.lyrics(for: track) }
        // Instrumental versions have no words; the original's lyrics would only mislead.
        if track.title.range(of: #"(?i)\b(instrumental|violin|piano|guitar|flute|cello|karaoke|bgm|sax)\b"#, options: .regularExpression) != nil { return [] }
        let key = cacheKey(track)
        let file = cacheDir.appendingPathComponent(key + ".v4.lrc")
        if let cached = try? String(contentsOf: file, encoding: .utf8), !cached.isEmpty {
            if cached != noneMark { return parse(readable(cached)) }
            // "None found" is remembered for a day, so songs without lyrics don't hit the network every time.
            let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { -$0.timeIntervalSinceNow } ?? .infinity
            if age < 86_400 { return [] }
        }
        // The same song asked for twice at once (track readers settling) shares one lookup.
        let lrc = await Inflight.shared.run(key) { await find(track) }
        try? (lrc ?? noneMark).write(to: file, atomically: true, encoding: .utf8)
        return lrc.map { parse(readable($0)) } ?? []
    }

    private static let noneMark = "#none"

    /// The lyrics as published (before any English-letter conversion), line for
    /// line with `fetch`: what the meaning is translated from.
    static func originalLines(for track: Track) -> [String]? {
        let file = cacheDir.appendingPathComponent(cacheKey(track) + ".v4.lrc")
        guard let raw = try? String(contentsOf: file, encoding: .utf8), raw != noneMark else { return nil }
        return parse(raw).map(\.text)
    }

    /// Warms the cache for a song that's about to play (queued or next up).
    static func prefetch(_ track: Track) {
        Task.detached(priority: .utility) { _ = await fetch(for: track) }
    }

    private actor Inflight {
        static let shared = Inflight()
        private var tasks: [String: Task<String?, Never>] = [:]
        func run(_ key: String, _ work: @escaping @Sendable () async -> String?) async -> String? {
            if let t = tasks[key] { return await t.value }
            let t = Task { await work() }
            tasks[key] = t
            let v = await t.value
            tasks[key] = nil
            return v
        }
    }

    /// Tries hard to find synced lyrics: exact match, cleaned-up title, a loose
    /// search, a second source, and finally plain lyrics timed across the song.
    private static func find(_ track: Track) async -> String? {
        let title = cleanTitle(track.title), artist = mainArtist(track.artist)
        var plain: String?

        func lrclibGet(_ t: String, _ a: String) async -> [String: Any]? {
            var c = URLComponents(string: "https://lrclib.net/api/get")!
            c.queryItems = [.init(name: "artist_name", value: a), .init(name: "track_name", value: t)]
            if track.duration > 0 { c.queryItems!.append(.init(name: "duration", value: String(Int(track.duration.rounded())))) }
            return await request(c.url!) as? [String: Any]
        }
        func lrclibSearch(_ q: String) async -> [[String: Any]] {
            var c = URLComponents(string: "https://lrclib.net/api/search")!
            c.queryItems = [.init(name: "q", value: q)]
            return await request(c.url!) as? [[String: Any]] ?? []
        }
        func pick(_ list: [[String: Any]]) -> String? {
            let ok = list.compactMap { i -> (String, Double)? in
                if plain == nil, let p = i["plainLyrics"] as? String, !p.isEmpty { plain = p }
                guard let l = i["syncedLyrics"] as? String, !l.isEmpty else { return nil }
                let d = track.duration > 0 ? abs((i["duration"] as? Double ?? 0) - track.duration) : 0
                return d < 8 ? (l, d) : nil
            }
            // Prefer English letters, then the closest length.
            return (ok.filter { latinShare($0.0) >= 0.85 }.min { $0.1 < $1.1 } ?? ok.min { $0.1 < $1.1 })?.0
        }

        for (t, a) in [(track.title, track.artist), (title, artist)] {
            if let hit = await lrclibGet(t, a) {
                if plain == nil { plain = hit["plainLyrics"] as? String }
                if let l = hit["syncedLyrics"] as? String, !l.isEmpty, latinShare(l) >= 0.6 { return l }
            }
        }
        for q in ["\(title) \(artist)", title] {
            if let l = pick(await lrclibSearch(q)) { return l }
        }
        _ = plain // guessed timings never match the singing, so only truly synced lyrics are used
        return nil
    }

    /// Plain lyrics timed across the song, weighted by line length.
    private static func estimate(_ plain: String, duration: Double) -> String {
        let lines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        let start = min(15, duration * 0.08), end = duration * 0.94
        let weights = lines.map { Double($0.count) + 12 }
        let total = weights.reduce(0, +)
        var t = start, out = ""
        for (i, line) in lines.enumerated() {
            out += String(format: "[%02d:%05.2f]", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) + line + "\n"
            t += (end - start) * weights[i] / total
        }
        return out
    }

    /// "Tum Hi Ho (From \"Aashiqui 2\") - Remastered" → "Tum Hi Ho".
    static func cleanTitle(_ t: String) -> String {
        var s = t.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        if let r = s.range(of: " - ") { s = String(s[..<r.lowerBound]) }
        s = s.replacingOccurrences(of: #"\s+(feat|ft)\.?\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let c = s.trimmingCharacters(in: .whitespaces)
        return c.isEmpty ? t : c
    }

    /// "Mithoon & Arijit Singh, Shreya" → "Mithoon".
    static func mainArtist(_ a: String) -> String {
        let parts = a.components(separatedBy: CharacterSet(charactersIn: ",&")).map { $0.trimmingCharacters(in: .whitespaces) }
        let first = parts.first ?? a
        return first.replacingOccurrences(of: #"\s+(feat|ft)\.?\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    // MARK: English letters

    /// Share of letters that are Latin (A–Z with accents).
    static func latinShare(_ s: String) -> Double {
        var latin = 0, letters = 0
        for u in s.unicodeScalars where u.properties.isAlphabetic {
            letters += 1
            if u.value < 0x250 { latin += 1 }
        }
        return letters == 0 ? 1 : Double(latin) / Double(letters)
    }

    /// Lyrics in another script (Hindi, Punjabi, Urdu…) written in plain English
    /// letters, the way people type them: "तुझे देखा तो" → "tujhe dekha to".
    static func readable(_ lrc: String) -> String {
        guard Settings.shared.romanLyrics, latinShare(lrc) < 0.6 else { return lrc }
        return lrc.components(separatedBy: "\n").map(romanizeLine).joined(separator: "\n")
    }

    private static func romanizeLine(_ line: String) -> String {
        var out = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            out += romanizeWord(word)
            word = ""
        }
        for ch in line {
            if ch.isLetter || ch.unicodeScalars.contains(where: { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }) {
                word.append(ch)
            } else {
                flush()
                out.append(ch)
            }
        }
        flush()
        return out
    }

    private static func romanizeWord(_ w: String) -> String {
        guard latinShare(w) < 1 else { return w }
        var r = w.applyingTransform(.toLatin, reverse: false) ?? w
        // Nasal marks the way people write them: "maiṁ" → "main".
        r = r.replacingOccurrences(of: "ṁ", with: "n").replacingOccurrences(of: "m̐", with: "n")
        r = r.applyingTransform(.stripDiacritics, reverse: false) ?? r
        r = r.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "~", with: "")
        // Indic scripts read a silent "a" after a final consonant: "दिल" is "dil", not "dila".
        if let last = w.unicodeScalars.last, isIndicConsonant(last), r.count > 2, r.hasSuffix("a") {
            r.removeLast()
        }
        return r.lowercased()
    }

    private static func isIndicConsonant(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x0915...0x0939, 0x0958...0x095F, // Devanagari
             0x0A15...0x0A39, 0x0A59...0x0A5E, // Gurmukhi
             0x0995...0x09B9: return true      // Bengali
        default: return false
        }
    }

    private static func request(_ url: URL) async -> Any? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Cantica/1.0 (https://github.com/rvrdn-mn/cantica)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

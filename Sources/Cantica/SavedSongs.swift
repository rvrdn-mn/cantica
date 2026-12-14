import Foundation

/// One "Saved" list for songs from any app (YouTube, Apple Music, Spotify),
/// kept only on this Mac in ~/Library/Application Support/Cantica/saved.json.
/// Nothing is uploaded, and no account is needed.
final class SavedSongs {
    static let shared = SavedSongs()

    /// Newest first.
    private(set) var items: [SearchResult] = []

    private struct Entry: Codable {
        var id: String
        var title: String
        var artist: String
        var kind: String
        var art: String?
        var link: String?
    }

    static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cantica/saved.json")

    /// A saved song with no ID from its app (e.g. YouTube in a browser) is found again by name when played.
    static func needsLookup(_ r: SearchResult) -> Bool { r.id.hasPrefix("find:") }
    static func lookupID(title: String, artist: String) -> String { "find:\(title)|\(artist)" }

    private init() { load() }

    func contains(title: String, artist: String) -> Bool {
        items.contains { Self.same($0, title, artist) }
    }

    /// Saves it, or takes it out if it's already there. Returns whether it's saved now.
    @discardableResult
    func toggle(_ r: SearchResult) -> Bool {
        if contains(title: r.title, artist: r.artist) { remove(r); return false }
        items.insert(r, at: 0)
        save()
        return true
    }

    func remove(_ r: SearchResult) {
        items.removeAll { $0.id == r.id || Self.same($0, r.title, r.artist) }
        save()
    }

    private static func same(_ r: SearchResult, _ title: String, _ artist: String) -> Bool {
        r.title.lowercased() == title.lowercased() && r.artist.lowercased() == artist.lowercased()
    }

    private static func name(_ k: SearchResult.Kind) -> String {
        switch k { case .library: return "library"; case .appleMusic: return "appleMusic"; case .youtube: return "youtube"; case .spotify: return "spotify" }
    }
    private static func kind(_ s: String) -> SearchResult.Kind {
        switch s { case "appleMusic": return .appleMusic; case "youtube": return .youtube; case "spotify": return .spotify; default: return .library }
    }
    private static func label(_ k: SearchResult.Kind) -> String {
        switch k { case .youtube: return "YouTube"; case .spotify: return "Spotify"; default: return "Apple Music" }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.file), let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        items = entries.map {
            let k = Self.kind($0.kind)
            return SearchResult(id: $0.id, title: $0.title, artist: $0.artist, kind: k, detail: Self.label(k),
                                art: $0.art.flatMap(URL.init(string:)), link: $0.link.flatMap(URL.init(string:)))
        }
    }

    private func save() {
        let entries = items.map { Entry(id: $0.id, title: $0.title, artist: $0.artist, kind: Self.name($0.kind),
                                        art: $0.art?.absoluteString, link: $0.link?.absoluteString) }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }

    /// For a song being saved: how the row reads.
    static func detail(for k: SearchResult.Kind) -> String { label(k) }
}

import AppKit

/// A chart you can open from Search. Apple Music's come from Apple's public
/// feed; Spotify's open in the Spotify app; YouTube's are YouTube searches.
struct ChartRef: Identifiable, Hashable {
    enum Ref: Hashable {
        case appleFeed(String)      // Apple's public most-played feed, by country code
        case spotifyPlaylist(String)
        case youtubeSearch(String)
    }
    let name: String
    var detail = ""
    let ref: Ref
    var link: URL? = nil            // where "Open" takes a whole chart
    var id: String { "\(ref)" }
    var source: PanelModel.Source {
        switch ref {
        case .appleFeed: return .music
        case .spotifyPlaylist: return .spotify
        case .youtubeSearch: return .youtube
        }
    }
}

enum Charts {
    private static var country: String { (Locale.current.region?.identifier ?? "US").lowercased() }

    private static func countryName(_ cc: String) -> String {
        Locale.current.localizedString(forRegionCode: cc.uppercased()) ?? cc.uppercased()
    }

    /// Spotify's own chart playlists (checked live: Top 50s, Top Songs, editorial hits).
    private static let spotify: [(String, String)] = [
        ("Top 50 · Global", "37i9dQZEVXbMDoHDwVN2tF"), ("Top 50 · India", "37i9dQZEVXbLZ52XmnySJg"),
        ("Top 50 · USA", "37i9dQZEVXbLRQDuF5jeBp"), ("Top 50 · UK", "37i9dQZEVXbLnolsZ8PSNw"),
        ("Top Songs · Global (weekly)", "37i9dQZEVXbNG2KDcFcKOF"), ("Top Songs · India (weekly)", "37i9dQZEVXbMWDif5SCBJq"),
        ("Today's Top Hits", "37i9dQZF1DXcBWIGoYBM5M"), ("Trending Now India", "37i9dQZF1DXbVhgADFy3im"),
        ("Hot Hits Hindi", "37i9dQZF1DX0XUfTFmNBRM"), ("Punjabi 101", "37i9dQZF1DX5cZuAHLNjGz"),
        ("RapCaviar", "37i9dQZF1DX0XUsuxWHRQd"), ("mint", "37i9dQZF1DX4dyzvuaRJ0n"),
    ]

    private static let youtube = [
        "Trending music", "Top songs this week global", "Top songs this week India", "Top Hindi songs this week",
        "Top Punjabi songs this week", "Top English pop songs", "Top hip hop songs this week", "Top K-pop songs",
        "Top lofi music", "New music this week",
    ]

    /// The charts for one app that need no network to list.
    static func basic(for source: PanelModel.Source) -> [ChartRef] {
        switch source {
        case .spotify:
            return spotify.map { ChartRef(name: $0.0, detail: "Spotify", ref: .spotifyPlaylist($0.1),
                                          link: URL(string: "spotify:playlist:\($0.1)")) }
        case .youtube:
            return youtube.map { ChartRef(name: $0, detail: "YouTube", ref: .youtubeSearch($0)) }
        case .music:
            return Set([country, "us", "gb", "in"]).sorted { a, b in a == country ? true : (b == country ? false : a < b) }
                .map { ChartRef(name: "Top Songs · \(countryName($0))", detail: "Apple Music", ref: .appleFeed($0)) }
        }
    }

    /// Typing in Search also finds charts: for YouTube, the search itself.
    static func search(_ q: String, source: PanelModel.Source) async -> [ChartRef] {
        switch source {
        case .spotify, .music: return []
        case .youtube: return [ChartRef(name: q, detail: "YouTube search", ref: .youtubeSearch(q))]
        }
    }

    /// The songs in a chart.
    static func songs(_ chart: ChartRef) async -> [SearchResult] {
        switch chart.ref {
        case let .appleFeed(cc):
            return await Player.topSongs(country: cc)
        case .spotifyPlaylist:
            return [] // opens in the Spotify app instead
        case let .youtubeSearch(q):
            return await BrowserMusic.search(q)
        }
    }
}

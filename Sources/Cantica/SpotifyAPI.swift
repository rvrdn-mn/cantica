import AppKit
import CryptoKit

/// Spotify's official Web API, signed in with your own Spotify account.
///
/// Uses a free "Client ID" from developer.spotify.com (Dashboard › Create app,
/// Redirect URI: cantica://spotify-callback, Web API). No password ever
/// passes through this app: you sign in on Spotify's own page in your
/// browser (PKCE), and the tokens are kept in your Keychain.
/// With it: real Spotify search, your playlists (and adding songs to them),
/// and songs that play directly instead of opening a search page.
final class SpotifyAPI {
    static let shared = SpotifyAPI()
    static let redirect = "cantica://spotify-callback"
    // Only what the app uses: read your playlists, add to them, make one. Playback goes
    // through the Spotify app itself, so no access to your player or listening is asked for.
    private static let scopes = "playlist-read-private playlist-read-collaborative playlist-modify-private playlist-modify-public"

    var clientID: String? {
        get {
            if let own = UserDefaults.standard.string(forKey: "spotifyClientID"), !own.isEmpty { return own }
            return Self.builtInClientID
        }
        set { UserDefaults.standard.set(newValue, forKey: "spotifyClientID") }
    }
    /// The Client ID shipped with the app (Info.plist "SpotifyClientID"), so people
    /// can just sign in. A Client ID is public by design (PKCE has no secret).
    static var builtInClientID: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String,
              !id.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return id
    }
    var isConnected: Bool { refreshToken != nil && clientID != nil }
    var onChange: () -> Void = {}

    private var verifier: String?
    private var state: String?
    private var accessToken: String?
    private var expires = Date.distantPast

    // MARK: Signing in

    func connect() {
        guard let clientID, !clientID.isEmpty else { return }
        let v = Self.randomString(64)
        verifier = v
        let st = Self.randomString(32)
        state = st
        let challenge = Data(SHA256.hash(data: Data(v.utf8))).base64URL
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [.init(name: "client_id", value: clientID), .init(name: "response_type", value: "code"),
                        .init(name: "redirect_uri", value: Self.redirect), .init(name: "code_challenge_method", value: "S256"),
                        .init(name: "code_challenge", value: challenge), .init(name: "scope", value: Self.scopes),
                        .init(name: "state", value: st)]
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    /// cantica://spotify-callback?code=… from the browser.
    func handle(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // Only the sign-in this app started: the state must match, and it's used once.
        guard url.absoluteString.hasPrefix(Self.redirect),
              let code = items.first(where: { $0.name == "code" })?.value,
              let sent = state, items.first(where: { $0.name == "state" })?.value == sent,
              let verifier, let clientID else {
            Diag.log("spotify: sign-in didn't complete")
            return
        }
        state = nil
        self.verifier = nil
        Task { @MainActor in
            let ok = await token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect,
                                  "client_id": clientID, "code_verifier": verifier])
            Diag.log("spotify: \(ok ? "connected" : "sign-in failed")")
            self.onChange()
        }
    }

    func disconnect() {
        refreshToken = nil
        accessToken = nil
        onChange()
    }

    private func token(_ form: [String: String]) async -> Bool {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let at = j["access_token"] as? String else { return false }
        accessToken = at
        expires = Date().addingTimeInterval(((j["expires_in"] as? Double) ?? 3600) - 60)
        if let rt = j["refresh_token"] as? String { refreshToken = rt }
        return true
    }

    private func validToken() async -> String? {
        if let accessToken, Date() < expires { return accessToken }
        guard let rt = refreshToken, let clientID else { return nil }
        return await token(["grant_type": "refresh_token", "refresh_token": rt, "client_id": clientID]) ? accessToken : nil
    }

    // MARK: Calls

    @discardableResult
    func call(_ method: String, _ path: String, body: [String: Any]? = nil) async -> (status: Int, json: Any?) {
        guard let t = await validToken(), let url = URL(string: "https://api.spotify.com/v1" + path) else { return (0, nil) }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = method
        req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        } else if method != "GET" {
            req.httpBody = Data()
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return (0, nil) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { Diag.log("spotify \(method) \(path): \(status)") }
        return (status, data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data))
    }

    func search(_ q: String) async -> [SearchResult] {
        let term = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let j = await call("GET", "/search?type=track&limit=12&q=\(term)").json as? [String: Any],
              let items = (j["tracks"] as? [String: Any])?["items"] as? [[String: Any]] else { return [] }
        return items.compactMap(Self.track)
    }

    static func track(_ t: [String: Any]) -> SearchResult? {
        guard let uri = t["uri"] as? String, let name = t["name"] as? String else { return nil }
        let artist = (t["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? ""
        let art = (((t["album"] as? [String: Any])?["images"] as? [[String: Any]])?.last?["url"] as? String).flatMap(URL.init(string:))
        let ms = (t["duration_ms"] as? Double) ?? 0
        return SearchResult(id: uri, title: name, artist: artist, kind: .spotify, detail: ms > 0 ? timeString(ms / 1000) : "", art: art)
    }

    /// The best Spotify match for a song found elsewhere (so it can play directly).
    func uri(for title: String, artist: String) async -> String? {
        await search("\(title) \(artist)").first?.id
    }

    /// Your playlists you can add to.
    func myPlaylists() async -> [(id: String, name: String)] {
        guard let j = await call("GET", "/me/playlists?limit=50").json as? [String: Any],
              let items = j["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { p in
            guard let id = p["id"] as? String, let name = p["name"] as? String else { return nil }
            return (id, name)
        }
    }

    func add(_ uri: String, toPlaylist id: String) async -> Bool {
        (200..<300).contains(await call("POST", "/playlists/\(id)/tracks", body: ["uris": [uri]]).status)
    }

    func newPlaylist(_ name: String, with uri: String) async -> Bool {
        guard let me = await call("GET", "/me").json as? [String: Any], let uid = me["id"] as? String,
              let p = await call("POST", "/users/\(uid)/playlists", body: ["name": name, "public": false]).json as? [String: Any],
              let pid = p["id"] as? String else { return false }
        return await add(uri, toPlaylist: pid)
    }

    // MARK: Keychain

    private var refreshToken: String? {
        get { Keychain.get("Cantica.Spotify", "refresh") }
        set { Keychain.set("Cantica.Spotify", "refresh", newValue) }
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<n).map { _ in chars.randomElement()! })
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

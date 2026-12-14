import AppKit

/// Colour themes for the edge light and lyrics.
enum Theme: String, CaseIterable {
    case album, nebula, ember, aurora, moonlight

    /// Set from the current cover; nil until there is one (or it is black and white).
    static var albumColors: [NSColor]?

    var title: String {
        switch self {
        case .album: return "From album art"
        case .nebula: return "Nebula"
        case .ember: return "Ember"
        case .aurora: return "Aurora"
        case .moonlight: return "Moonlight"
        }
    }

    /// Colours used around the conic gradient of the edge light.
    var colors: [NSColor] {
        switch self {
        case .album: return Theme.albumColors ?? Theme.nebula.colors
        case .nebula: return [.hex(0xA78BFA), .hex(0x818CF8), .hex(0x67E8F9), .hex(0xF0ABFC)]
        case .ember: return [.hex(0xFB923C), .hex(0xF87171), .hex(0xF9A8D4), .hex(0xFCD34D)]
        case .aurora: return [.hex(0x6EE7B7), .hex(0x67E8F9), .hex(0x93C5FD), .hex(0xBEF264)]
        case .moonlight: return [.hex(0xF4F4F5), .hex(0xC7D2FE), .hex(0xFFFFFF), .hex(0xE0E7FF)]
        }
    }

    var accent: NSColor { colors[0] }
}

enum GlowStrength: String, CaseIterable {
    case subtle, normal, vivid
    var title: String { rawValue.capitalized }
    var gain: CGFloat {
        switch self {
        case .subtle: return 0.45
        case .normal: return 0.7
        case .vivid: return 1.0
        }
    }
}

enum EdgeStyle: String, CaseIterable {
    case notch, off
    var title: String {
        switch self {
        case .notch: return "Around the notch"
        case .off: return "Off"
        }
    }
}

enum YouTubeWhenHidden: String, CaseIterable {
    case mini, pause
    var title: String { self == .mini ? "Keep playing in a small video" : "Pause" }
}

enum LyricsStyle: String, CaseIterable {
    case line, constellation
    var title: String { self == .constellation ? "Constellation" : "Single line" }
}

enum LockStyle: String, CaseIterable {
    case scene, card, off
    var title: String {
        switch self {
        case .scene: return "Full scene"
        case .card: return "Simple card"
        case .off: return "Off"
        }
    }
}

enum LyricsPlacement: String, CaseIterable {
    case notch, bottom, off
    var title: String {
        switch self {
        case .notch: return "Under the notch"
        case .bottom: return "Bottom of screen"
        case .off: return "Off"
        }
    }
}

/// UserDefaults-backed settings. Posts `Settings.changed` on every change.
final class Settings {
    static let shared = Settings()
    static let changed = Notification.Name("com.rvrdn.cantica.settingsChanged")
    private let d = UserDefaults.standard

    private func get<T: RawRepresentable>(_ key: String, _ def: T) -> T where T.RawValue == String {
        d.string(forKey: key).flatMap(T.init(rawValue:)) ?? def
    }
    private func set(_ key: String, _ value: Any) {
        d.set(value, forKey: key)
        NotificationCenter.default.post(name: Settings.changed, object: nil)
    }

    var theme: Theme {
        get { get("theme", Theme.album) }
        set { set("theme", newValue.rawValue) }
    }
    var strength: GlowStrength {
        get { get("strength", GlowStrength.normal) }
        set { set("strength", newValue.rawValue) }
    }
    var lyrics: LyricsPlacement {
        get { get("lyrics", LyricsPlacement.notch) }
        set { set("lyrics", newValue.rawValue) }
    }
    var lyricsStyle: LyricsStyle {
        get { get("lyricsStyle", LyricsStyle.line) } // the constellation is the lock screen's hero
        set { set("lyricsStyle", newValue.rawValue) }
    }
    private func flag(_ key: String, _ def: Bool) -> Bool { d.object(forKey: key) as? Bool ?? def }
    /// Album art and a level meter beside the notch while music plays.
    var island: Bool { get { flag("island", true) } set { set("island", newValue) } }
    /// Briefly show the new song at the notch.
    var peek: Bool { get { flag("peek", true) } set { set("peek", newValue) } }
    /// ⌃⌥Space opens the player.
    var hotkey: Bool { get { flag("hotkey", true) } set { set("hotkey", newValue) } }
    /// What to show over the lock screen while music plays.
    var lockStyle: LockStyle {
        get {
            if let s = d.string(forKey: "lockStyle"), let v = LockStyle(rawValue: s) { return v }
            return d.object(forKey: "lockScreen") as? Bool == false ? .off : .scene // older versions
        }
        set { set("lockStyle", newValue.rawValue) }
    }
    /// Show lyrics in other scripts (Hindi, Punjabi…) in English letters.
    var romanLyrics: Bool { get { flag("romanLyrics", true) } set { set("romanLyrics", newValue) } }
    /// Look for YouTube / YouTube Music in browsers while sound plays.
    var youtube: Bool { get { flag("youtube", false) } set { set("youtube", newValue) } }
    /// YouTube playing from the notch while the notch is closed (its rules don't allow a hidden player).
    var youTubeWhenHidden: YouTubeWhenHidden {
        get { get("youTubeWhenHidden", YouTubeWhenHidden.mini) }
        set { set("youTubeWhenHidden", newValue.rawValue) }
    }
    /// Your own YouTube Data API key (optional): search through YouTube's official API.
    /// Kept in the Keychain; a key saved in preferences by an older version moves there.
    var youTubeAPIKey: String {
        get {
            if let cached = Self.ytKey { return cached }
            if let old = d.string(forKey: "youTubeAPIKey") {
                d.removeObject(forKey: "youTubeAPIKey")
                Keychain.set("Cantica.YouTube", "apiKey", old)
            }
            let k = Keychain.get("Cantica.YouTube", "apiKey") ?? ""
            Self.ytKey = k
            return k
        }
        set {
            let k = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.ytKey = k
            Keychain.set("Cantica.YouTube", "apiKey", k) // nothing else to redo
        }
    }
    private static var ytKey: String?

    var edge: EdgeStyle {
        get {
            if let s = d.string(forKey: "edge") { return EdgeStyle(rawValue: s) ?? .notch } // "frame" (removed) → notch
            return .off // calm by default: no light around the screen while you work
        }
        set { set("edge", newValue.rawValue) }
    }
    /// Only glow while Spotify / Music is playing (ignores system sounds, videos, calls).
    var musicOnly: Bool {
        get { d.object(forKey: "musicOnly") as? Bool ?? true }
        set { set("musicOnly", newValue) }
    }
    /// Anything at all over the lock screen.
    var lockScreen: Bool { lockStyle != .off }
    /// Close the open notch by itself once the pointer has left it a while. Off keeps it pinned open.
    var autoClose: Bool { get { flag("autoClose", true) } set { set("autoClose", newValue) } }
    /// Keep the display awake on the lock screen while music plays (so the scene stays).
    var keepScreenOn: Bool { get { flag("keepScreenOn", true) } set { set("keepScreenOn", newValue) } }
    /// ⌥Space opens Search from anywhere.
    var searchShortcut: Bool { get { flag("searchShortcut", true) } set { set("searchShortcut", newValue) } }
    /// Hide the notch extras and lower the music while the microphone is in use.
    var quietDuringCalls: Bool { get { flag("quietDuringCalls", true) } set { set("quietDuringCalls", newValue) } }
    /// A local log for bug reports. It names the songs you play, so it's off by
    /// default, and turning it off deletes it.
    var troubleshootingLog: Bool {
        get { flag("troubleshootingLog", false) }
        set { set("troubleshootingLog", newValue); if !newValue { Diag.erase() } }
    }
    /// The welcome window has been seen.
    var setupDone: Bool { get { flag("setupDone", false) } set { set("setupDone", newValue) } }
    /// Music or Spotify: the player ▶︎ resumes when nothing is playing.
    var lastPlayer: String? {
        get { d.string(forKey: "lastPlayer") }
        set { if newValue != lastPlayer { d.set(newValue, forKey: "lastPlayer") } } // no change notice: not a setting you pick
    }
}

extension NSColor {
    static func hex(_ v: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255,
                alpha: alpha)
    }
}

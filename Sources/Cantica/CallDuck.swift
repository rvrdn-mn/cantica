import Foundation

/// Turning the music down for a call, and back up exactly, even across a quit:
/// each player's volume to go back to is kept (and saved by the app) until it has
/// really been put back. Pure logic (Foundation only) so scripts/test.sh can check it.
struct CallDuck: Equatable {
    /// Player → the volume it had before a call turned it down.
    private(set) var originals: [String: Int] = [:]

    /// The level a call turns a volume down to: a quarter, at least 3, never louder than it was.
    static func duckedLevel(_ v: Int) -> Int { min(v, max(3, v / 4)) }

    /// A call started while `app` plays at `volume`. Returns the volume to set.
    /// Still turned down from before (a restore that never happened): the first
    /// volume is kept, never the turned-down one.
    mutating func callStarted(app: String, volume: Int) -> Int {
        if originals[app] == nil { originals[app] = volume }
        return Self.duckedLevel(originals[app]!)
    }

    /// What to put back (each is forgotten only once `restored(app:)` says it was).
    var toRestore: [String: Int] { originals }

    /// `app`'s volume was put back.
    mutating func restored(app: String) { originals[app] = nil }

    /// Saved between launches (UserDefaults), so a quit during a call can't leave it down.
    var saved: [String: Int]? { originals.isEmpty ? nil : originals }
    init(saved: [String: Any]? = nil) {
        for (k, v) in saved ?? [:] { if let v = v as? Int { originals[k] = v } }
    }
}

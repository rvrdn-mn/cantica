import Foundation

/// Decides when the notch's queue takes over from the app that is playing.
/// Pure logic (Foundation only) so scripts/test.sh can check every case.
///
/// Two ways in:
///  - ahead: the song has `lead` seconds left, so the queued song starts before
///    the app's own next track or Autoplay suggestion can;
///  - fallback: that moment was missed (a late reading, the Mac slept) but the
///    song was in its last `window` seconds when it ended or changed.
/// A pause before the very end never counts as the song ending.
struct QueueHandoff {
    struct Reading: Equatable {
        var key: String?      // app|title|artist; nil when nothing is loaded
        var playing: Bool
        var position: Double  // seconds
        var duration: Double  // seconds; 0 when unknown
        /// Seconds since the player last told us its real playhead (the
        /// position in between is extrapolated, and a seek in the player isn't announced).
        var age: Double = 0
    }

    /// An extrapolated playhead older than this isn't trusted to end a song.
    static let maxAge = 4.0

    var lead: Double = 0.6
    var window: Double = 6
    /// The queued song just started, until it shows up. It takes a moment, and the
    /// player's own next song may show first: its arrival never counts as that song ending.
    private(set) var awaiting: String?
    mutating func started(title: String) { awaiting = title.lowercased() }
    static func title(ofKey k: String) -> String {
        let p = k.split(separator: "|", omittingEmptySubsequences: false)
        return (p.count >= 3 ? String(p[1]) : k).lowercased()
    }
    private func isAwaited(_ k: String?) -> Bool {
        guard let a = awaiting, !a.isEmpty, let k else { return false }
        let t = Self.title(ofKey: k)
        return !t.isEmpty && (t.contains(a) || a.contains(t))
    }

    private(set) var key: String?
    private(set) var nearEnd = false
    /// The song we already moved on from (so one ending never fires twice).
    private(set) var handedOff: String?
    /// A song that stopped at its very end while nothing was queued.
    private(set) var stoppedAtEnd: String?

    /// Seconds left in a reading, when it can be known.
    static func left(_ r: Reading) -> Double? {
        guard r.key != nil, r.duration > 10 else { return nil }
        return r.duration - r.position
    }

    /// Feed every reading (player change or timer tick). True: play the next queued song now.
    mutating func update(_ r: Reading, queued: Bool) -> Bool {
        var fire = false
        let left = Self.left(r)
        // Same song started again (repeat, or picked again): it may hand off again.
        if r.key == handedOff, let left, left > window + 1 { handedOff = nil }

        if r.key != key {
            // The watched song changed: if that happened at its end, it ended
            // (unless what came is the queued song we just started).
            if isAwaited(r.key) { awaiting = nil }
            else if nearEnd, let k = key, handedOff != k, queued { fire = true; handedOff = k }
            nearEnd = false
            stoppedAtEnd = nil
            key = r.key
        } else if !r.playing {
            // Stopped at the very end (no Autoplay) counts; a pause earlier doesn't.
            // (Only from a fresh reading: the player may have been moved back since.)
            let atEnd = left.map { $0 <= 1.5 } ?? false && r.age <= Self.maxAge
            if atEnd, nearEnd || stoppedAtEnd == key, let k = key, handedOff != k {
                if queued { fire = true; handedOff = k }
                // Ended with nothing queued: that ending is used up. Songs queued while it
                // sits there still start; a song picked in the player later isn't an ending.
                else { stoppedAtEnd = k }
            }
            if !atEnd || stoppedAtEnd == key { nearEnd = false }
        } else {
            stoppedAtEnd = nil
        }

        if r.playing, let left, let k = r.key, r.age <= Self.maxAge {
            nearEnd = left <= window
            if left <= lead, handedOff != k, queued, !fire { fire = true; handedOff = k }
        }
        return fire
    }

    static func app(ofKey k: String) -> String {
        String(k.split(separator: "|", omittingEmptySubsequences: false).first ?? "")
    }

    /// A Next from AirPods, Control Center, headphone buttons or Siri can't be caught
    /// before the player acts on it, only noticed afterwards. True when a change of song
    /// looks like that, so the queue's head should play instead of the player's own pick:
    /// the same app moved, mid-song, from a playing song to a new one that just started.
    /// Not a skip: a song near its end (that is an ending, `update` handles it), a pick made
    /// in the player's own window (it's in front), anything the notch itself asked for in the
    /// last 4 s, the queued song we started arriving late, and a change in a song's first 3 s
    /// (Previous goes back a song then, and can't be told apart from Next).
    func isUserSkip(previous p: Reading, now n: Reading, playerFrontmost: Bool, secondsSinceOurCommand: Double) -> Bool {
        guard let pk = p.key, let nk = n.key, pk != nk, Self.app(ofKey: pk) == Self.app(ofKey: nk),
              p.playing, n.playing, n.position < 4, p.position >= 3,
              !playerFrontmost, secondsSinceOurCommand >= 4, !isAwaited(nk),
              let left = Self.left(p), left > window else { return false }
        return true
    }

    /// A player said outright that a song ended (the in-app YouTube player).
    /// True unless that ending was already handed off.
    mutating func ended(key k: String, queued: Bool) -> Bool {
        guard queued, handedOff != k else { return false }
        handedOff = k
        nearEnd = false
        return true
    }

    /// The app extrapolates the playhead between real readings, and a seek made in
    /// the player itself (its scrubber, Control Center) isn't announced. How often
    /// to re-read it: tight while lyrics show or songs are queued, rarely otherwise.
    static func resyncInterval(precise: Bool, watchingQueue: Bool) -> Double {
        precise ? 1.5 : (watchingQueue ? 2 : 30)
    }

    /// Entering a song's last seconds with songs queued: read the exact playhead once.
    func wantsNearEndRefresh(_ r: Reading, queued: Bool, alreadyFor: String?) -> Bool {
        guard queued, r.playing, let left = Self.left(r) else { return false }
        return left < window + 2 && (alreadyFor != r.key || r.age > Self.maxAge)
    }

    /// How soon to look again: often near the end, rarely otherwise.
    static func nextCheck(_ r: Reading) -> Double {
        guard r.playing, let left = left(r) else { return 1 }
        if left > 8 { return min(5, left - 7) }
        return 0.15
    }
}

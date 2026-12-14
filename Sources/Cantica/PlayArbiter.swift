import Foundation

/// Only the newest pick plays. Every pick made from the notch (a search result,
/// Next with songs queued, a playlist) gets a number; the steps that start it run
/// later (an AppleScript waiting its turn, a catalogue lookup, a YouTube page),
/// so an older pick can land after a newer one. Each step asks whether its pick is
/// still current before starting anything, and when a player has started, this
/// says which players must stop. Pure logic (Foundation only) so scripts/test.sh
/// can check it.
struct PlayArbiter {
    enum Player: String, CaseIterable { case music = "Music", spotify = "Spotify", youtube = "YouTube" }

    private(set) var generation = 0
    /// The player the newest pick belongs to.
    private(set) var target: Player?

    /// A new pick. Returns its number.
    mutating func request(_ p: Player) -> Int {
        generation += 1
        target = p
        return generation
    }

    /// Still the newest pick: its next step may start playback.
    func isCurrent(_ gen: Int) -> Bool { gen == generation }

    /// A pick's player has started (its command ran, or the player was told to play).
    /// The newest pick: every other player stops. An older pick that landed late:
    /// what it started stops, unless the newest pick is in that same player (then the
    /// newest one's own command, which runs after it, replaces the song).
    func toStop(afterStarting p: Player, gen: Int) -> Set<Player> {
        if gen == generation { return Set(Player.allCases).subtracting([p]) }
        return p == target ? [] : [p]
    }
}

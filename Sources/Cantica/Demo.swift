import AppKit

/// `open "Cantica.app" --args --demo` runs the whole app against a few
/// made-up songs (cover, synced lyrics, a steady beat) without any player or
/// audio. Useful for trying the look, for screenshots, and for testing.
enum Demo {
    static let isOn = CommandLine.arguments.contains("--demo")

    struct Song {
        let track: Track
        let colors: [UInt32]
        let lrc: String
    }

    static let songs: [Song] = [
        Song(track: Track(app: "Demo", title: "Neon Tide", artist: "Aurelia Vance", duration: 64),
             colors: [0xF97316, 0xDB2777, 0x4C1D95],
             lrc: """
             [00:01.00]City lights are falling slow
             [00:05.00]Every street a river glow
             [00:09.00]Hold the night and let it go
             [00:13.00]We were never meant to know
             [00:17.50]Neon tide, carry me home
             [00:22.00]Through the dark I'm not alone
             [00:26.50]Neon tide, carry me home
             [00:31.00]Every heartbeat, every stone
             [00:36.00]City lights are falling slow
             [00:40.00]Hold the night and let it go
             [00:45.00]Neon tide
             """),
        Song(track: Track(app: "Demo", title: "Glass Gardens", artist: "Kito Moreau", duration: 58),
             colors: [0x10B981, 0x06B6D4, 0x1E3A8A],
             lrc: """
             [00:01.00]Morning breaks in shades of green
             [00:05.00]Glass and light and all between
             [00:09.50]Plant a word and watch it grow
             [00:14.00]Into something we both know
             [00:18.50]Glass gardens in the sun
             [00:23.00]Every colour, every one
             [00:28.00]Glass gardens, here we stay
             [00:33.00]Till the light has had its say
             """),
    ]

    static var index = 0
    static var current: Song { songs[index % songs.count] }

    static func song(for t: Track) -> Song? { songs.first { $0.track.title == t.title } }

    static func lyrics(for t: Track) -> [LyricLine] {
        song(for: t).map { Lyrics.parse($0.lrc) } ?? []
    }

    static func artwork(for t: Track) -> NSImage? {
        guard let s = song(for: t) else { return nil }
        return NSImage(size: NSSize(width: 600, height: 600), flipped: false) { r in
            NSGradient(colors: s.colors.map { NSColor.hex($0) })!.draw(in: r, angle: -50)
            // A soft sun and a horizon line, so it reads as cover art.
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 190, y: 230, width: 220, height: 220)).fill()
            NSColor.black.withAlphaComponent(0.25).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 600, height: 230)).fill()
            return true
        }
    }

    /// A steady 120 bpm pulse with a little movement in the bands.
    static func features(at t: Double) -> Features {
        let beat = Float(pow(max(0, cos(t * .pi * 2)), 8))
        let swell = Float(0.5 + 0.5 * sin(t * 0.7))
        return Features(level: 0.45 + 0.35 * swell, bass: 0.35 + 0.6 * beat, mid: 0.4 + 0.3 * Float(sin(t * 3.1) * 0.5 + 0.5),
                        high: 0.3 + 0.3 * Float(sin(t * 5.3) * 0.5 + 0.5), beatCount: Int(t), beatStrength: beat, silent: false)
    }
}

import AppKit
import Combine
import SwiftUI

// MARK: - Model

final class PanelModel: ObservableObject {
    enum Mode: Equatable { case hidden, island, toast, volume, expanded, search }
    enum Tab: Equatable { case none, lyrics, search, playlists, upNext, save, saved }
    enum Source: String, CaseIterable, Identifiable {
        case music = "Music", youtube = "YouTube", spotify = "Spotify"
        var id: String { rawValue }
    }

    @Published var mode: Mode = .hidden
    @Published var tab: Tab = .none
    @Published var title = ""
    @Published var artist = ""
    @Published var app = "Music"
    @Published var isPlaying = false
    @Published var duration: Double = 0
    @Published var position: Double = 0
    @Published var positionAt = Date()
    @Published var artwork: NSImage?
    @Published var colors: [Color] = [.white, .white]
    /// The level meter changes up to 20 times a second, so it lives in its own
    /// object: only the bars redraw, not the whole panel (that was the lag).
    let meter = LevelMeter()
    var levels: [CGFloat] {
        get { meter.levels }
        set { meter.levels = newValue }
    }
    @Published var lines: [LyricLine] = []
    /// English meaning of each line (same order as `lines`), when asked for.
    @Published var meanings: [String] = []
    @Published var canShowMeaning = false
    @Published var meaningNote: String?
    @Published var showMeaning = UserDefaults.standard.bool(forKey: "showMeaning") {
        didSet { UserDefaults.standard.set(showMeaning, forKey: "showMeaning"); if showMeaning { loadMeaning() } }
    }
    var loadMeaning: () -> Void = {}
    @Published var lineIndex: Int?
    @Published var lit = -1
    @Published var extras: PlayerExtras?
    @Published var volume: Double = 0.5
    @Published var query = ""
    @Published var source: Source = .music
    @Published var results: [SearchResult] = []
    @Published var playlists: [String] = []
    @Published var searching = false
    /// A short status line under search, e.g. while a song is being saved.
    @Published var notice: String?
    @Published var notch = CGSize.zero
    /// Blurred cover for the lock-screen scene, and how often it may redraw.
    @Published var backdrop: NSImage?
    @Published var sceneFPS: Double = 30

    var send: (PlayerCommand) -> Void = { _ in }
    var search: (String, Source) -> Void = { _, _ in }
    var playResult: (SearchResult) -> Void = { _ in }
    var fullScreen: () -> Void = {}
    var openAppleMusic: () -> Void = {}
    /// The notch's own queue (any source), suggestions and charts for the playing app.
    @Published var queue: [SearchResult] = []
    /// The one Saved list (any app's songs, kept on this Mac), and whether the playing song is in it.
    @Published var saved: [SearchResult] = []
    @Published var currentSaved = false
    var toggleSaved: () -> Void = {}
    var removeSaved: (SearchResult) -> Void = { _ in }
    @Published var suggestions: [SearchResult] = []
    /// Charts live inside Search: a list per app, one open chart's songs.
    @Published var showCharts = false
    @Published var chartList: [ChartRef] = []
    @Published var chartMatches: [ChartRef] = []
    @Published var openChart: ChartRef?
    @Published var charts: [SearchResult] = []
    @Published var listsLoading = false
    /// A YouTube song is playing inside the app; it can move to the browser.
    @Published var canOpenInYouTube = false
    var openInYouTube: () -> Void = {}
    var closeYouTube: () -> Void = {}
    var playAll: ([SearchResult]) -> Void = { _ in }
    var sourceChanged: (Source) -> Void = { _ in }
    /// "Save to playlist": where the playing song can go.
    struct SaveTarget: Identifiable, Hashable { let id: String; let name: String; var contains = false }
    @Published var saveTargets: [SaveTarget] = []
    @Published var saveNote: String?
    @Published var saveNeedsSignIn = false
    var loadSaveTargets: () -> Void = {}
    var saveTo: (SaveTarget) -> Void = { _ in }
    var saveToNew: (String) -> Void = { _ in }
    var loadSuggestions: () -> Void = {}
    var loadChartList: (Source) -> Void = { _ in }
    var openChartSongs: (ChartRef) -> Void = { _ in }
    var searchCharts: (String, Source) -> Void = { _, _ in }
    var enqueue: (SearchResult) -> Void = { _ in }
    var dequeue: (SearchResult) -> Void = { _ in }
    @Published var openPlaylist: String?
    @Published var playlistTracks: [SearchResult] = []
    var loadPlaylistTracks: (String) -> Void = { _ in }
    var enterSearch: () -> Void = {}
    var close: () -> Void = {}
    @Published var flash: String?
    var loadPlaylists: () -> Void = {}
    var hoverChanged: (Bool) -> Void = { _ in }
    var requestKeyboard: () -> Void = {}

    var accent: Color { colors.first ?? .white }
    var hasNotch: Bool { notch.height > 0 }
    var canSeek: Bool { duration > 0 }
    var currentLine: LyricLine? { lineIndex.flatMap { lines.indices.contains($0) ? lines[$0] : nil } }

    func time(at d: Date) -> Double {
        let t = isPlaying ? position + d.timeIntervalSince(positionAt) : position
        return duration > 0 ? min(duration, t) : t
    }

    func seek(_ t: Double) {
        position = t
        positionAt = Date()
        send(.seek(t))
    }
}

// MARK: - Building blocks

/// Black shape that hangs from the top edge, flaring outward where it meets it.
struct NotchShape: Shape {
    var radius: CGFloat
    var flare: CGFloat = 10

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let x0 = r.minX + flare, x1 = r.maxX - flare
        let rad = min(radius, (r.height) / 2, (x1 - x0) / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: x0, y: r.minY + flare), control: CGPoint(x: x0, y: r.minY))
        p.addLine(to: CGPoint(x: x0, y: r.maxY - rad))
        p.addQuadCurve(to: CGPoint(x: x0 + rad, y: r.maxY), control: CGPoint(x: x0, y: r.maxY))
        p.addLine(to: CGPoint(x: x1 - rad, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: x1, y: r.maxY - rad), control: CGPoint(x: x1, y: r.maxY))
        p.addLine(to: CGPoint(x: x1, y: r.minY + flare))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: x1, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Notch-hanging black on a notched screen, a floating dark card elsewhere.
struct PanelBackground: ViewModifier {
    let hasNotch: Bool
    let radius: CGFloat
    func body(content: Content) -> some View {
        if hasNotch {
            content
                .padding(.horizontal, 10)
                .background(NotchShape(radius: radius).fill(Color.black))
                .clipShape(NotchShape(radius: radius)) // keep the art's glow inside
        } else {
            content
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.black.opacity(0.92)))
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
        }
    }
}

struct ArtView: View {
    let image: NSImage?
    let size: CGFloat
    let corner: CGFloat
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.4, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Cover art floating on a soft glow of its own colours.
struct GlowingArt: View {
    let image: NSImage?
    let size: CGFloat
    let corner: CGFloat
    let tint: Color
    var body: some View {
        ArtView(image: image, size: size, corner: corner)
            .background(
                Group {
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: size, height: size)
                            .blur(radius: size * 0.28)
                            .opacity(0.75)
                    } else {
                        Circle().fill(tint.opacity(0.35)).blur(radius: size * 0.3)
                    }
                }
                .offset(y: size * 0.06)
            )
    }
}

final class LevelMeter: ObservableObject {
    @Published var levels: [CGFloat] = [0.25, 0.25, 0.25, 0.25]
    /// Times the levels changed (the self-test checks the rate).
    private(set) var changes = 0
    init() {}
    func set(_ l: [CGFloat]) { if l != levels { levels = l; changes += 1 } }
}

/// A small level meter fed by the audio analyser.
struct MiniBars: View {
    @ObservedObject var meter: LevelMeter
    let color: Color
    var height: CGFloat = 14
    private var levels: [CGFloat] { meter.levels }
    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: max(3, height * min(1, levels[i])))
            }
        }
        .frame(height: height)
        // No implicit animation: at 20 updates a second it kept SwiftUI drawing every
        // display frame (the main cost while playing with the notch closed).
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 15
    var active = false
    var tint: Color = .white
    var dim = false
    let action: () -> Void
    @StateObject private var ui = ViewFlags()

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? tint : Color.white.opacity(dim ? 0.35 : (ui.hover ? 1 : 0.85)))
                .frame(width: size + 18, height: size + 16)
                .background(Circle().fill(Color.white.opacity(ui.hover ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .onHover { ui.hover = $0 }
    }
}

/// Small bits of per-view state (SwiftUI's State macro needs Xcode's plugin).
final class ViewFlags: ObservableObject {
    @Published var hover = false
    @Published var drag: Double?
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Thin capsule slider used for the playhead and volume.
struct ThinSlider: View {
    let value: Double // 0...1
    var colors: [Color]
    var enabled = true
    var onChange: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void
    @StateObject private var ui = ViewFlags()

    var body: some View {
        GeometryReader { g in
            let v = ui.drag ?? value
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Capsule()
                    .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(ui.hover || ui.drag != nil ? 6 : 4, g.size.width * min(1, max(0, v))))
            }
            .frame(height: enabled && (ui.hover || ui.drag != nil) ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { e in
                    guard enabled else { return }
                    let f = min(1, max(0, e.location.x / g.size.width))
                    ui.drag = f
                    onChange(f)
                }
                .onEnded { e in
                    guard enabled else { return }
                    onEnd(min(1, max(0, e.location.x / g.size.width)))
                    ui.drag = nil
                })
            .animation(.easeOut(duration: 0.15), value: ui.hover)
        }
        .frame(height: 12)
        .onHover { ui.hover = $0 }
    }
}

func timeString(_ t: Double) -> String {
    guard t.isFinite, t >= 0 else { return "0:00" }
    let s = Int(t.rounded(.down))
    return String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Root

struct PanelRoot: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        PanelContent(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea() // the notch is exactly where this belongs
            .animation(.spring(response: 0.46, dampingFraction: 0.82), value: model.mode)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.tab)
            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.showCharts)
            .preferredColorScheme(.dark)
    }
}

/// What is on show, at its natural size (also measured to size the window).
struct PanelContent: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        content.fixedSize()
    }

    @ViewBuilder private var content: some View {
        switch model.mode {
        case .hidden:
            Color.clear.frame(width: 1, height: 1)
        case .island:
            IslandView(model: model).transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
        case .volume:
            VolumeHUD(model: model).transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
        case .toast:
            ToastView(model: model).transition(.opacity.combined(with: .scale(scale: 0.7, anchor: .top)))
        case .expanded:
            ExpandedView(model: model).transition(.opacity.combined(with: .scale(scale: 0.55, anchor: .top)).combined(with: .blurFade))
        case .search:
            SearchBarView(model: model).transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .top)).combined(with: .blurFade))
        }
    }
}


// MARK: - Closed island, peek and volume

/// Slim pill hugging the notch: cover on the left, level meter on the right.
struct IslandView: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        HStack(spacing: 0) {
            ArtView(image: model.artwork, size: 20, corner: 5).frame(width: 34)
            Color.clear.frame(width: model.notch.width)
            MiniBars(meter: model.meter, color: model.accent, height: 13).frame(width: 34)
        }
        .frame(height: model.notch.height)
        .overlay(alignment: .bottom) { if model.duration > 0 { progress } }
        .modifier(PanelBackground(hasNotch: true, radius: 9))
    }

    /// How far into the song, as a hairline under the notch (redrawn once a second).
    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let f = min(1, max(0, model.time(at: tl.date) / model.duration))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(model.accent.opacity(0.85)).frame(width: g.size.width * f)
                }
            }
            .frame(height: 1.5)
            .padding(.horizontal, 12)
            .padding(.bottom, 2)
            // No animation: a 1-second linear slide never stops, so SwiftUI would redraw the
            // whole notch on every display frame (~8% CPU while playing). A once-a-second
            // step of about a point is invisible on a hairline.
        }
    }
}

/// The new song, for a moment, Dynamic Island style.
struct ToastView: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        VStack(spacing: 0) {
            if model.hasNotch { Color.clear.frame(height: model.notch.height) }
            HStack(spacing: 11) {
                ArtView(image: model.artwork, size: 34, corner: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(model.artist).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 10)
                MiniBars(meter: model.meter, color: model.accent, height: 15)
            }
            .padding(.horizontal, 14)
            .padding(.top, model.hasNotch ? 4 : 10)
            .padding(.bottom, 10)
        }
        .frame(width: max(model.notch.width + 150, 330))
        .modifier(PanelBackground(hasNotch: model.hasNotch, radius: 22))
    }
}

struct VolumeHUD: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        let symbol = model.volume < 0.01 ? "speaker.slash.fill" : (model.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
        HStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 70)
            Color.clear.frame(width: model.notch.width)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18))
                Capsule().fill(model.accent).frame(width: 52 * model.volume)
            }
            .frame(width: 52, height: 5)
            .frame(width: 70)
        }
        .frame(height: max(model.notch.height, 30))
        .modifier(PanelBackground(hasNotch: model.hasNotch, radius: 10))
        .animation(.easeOut(duration: 0.12), value: model.volume)
    }
}

// MARK: - Expanded player

struct ExpandedView: View {
    @ObservedObject var model: PanelModel

    /// Lists open beside the player (wider, never taller), so the panel
    /// covers a strip of the screen's width instead of reaching down into it.
    private let paneWidth: CGFloat = 300

    var body: some View {
        VStack(spacing: 0) {
            if model.hasNotch { Color.clear.frame(height: model.notch.height) }
            HStack(alignment: .top, spacing: 0) {
                player.frame(width: 420)
                if model.tab != .none { Color.clear.frame(width: paneWidth + 17) }
            }
            .overlay(alignment: .topTrailing) {
                if model.tab != .none {
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                            .padding(.top, model.hasNotch ? 10 : 20).padding(.bottom, 18)
                        pane
                            .id(model.tab)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -18)).combined(with: .blurFade),
                                                    removal: .opacity.combined(with: .blurFade)))
                            .frame(width: paneWidth)
                            .padding(.leading, 16)
                            .padding(.top, model.hasNotch ? 8 : 18)
                            .padding(.bottom, 14)
                    }
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -30)).combined(with: .blurFade),
                                            removal: .opacity.combined(with: .offset(x: -30)).combined(with: .blurFade)))
                }
            }
        }
        .modifier(PanelBackground(hasNotch: model.hasNotch, radius: 30))
        .onHover { model.hoverChanged($0) }
    }

    /// YouTube playing from the notch: its video is shown (YouTube's rules: on screen, 200 px or more, nothing over it).
    private var showsVideo: Bool { model.canOpenInYouTube && model.app == "YouTube" }

    private var player: some View {
        VStack(spacing: 12) {
            if showsVideo {
                YouTubeVideo().frame(width: 380, height: 214).transition(.opacity)
            }
            header
            TimelineView(.periodic(from: .now, by: 0.5)) { tl in scrubber(now: model.time(at: tl.date)) }
            controls
            if model.extras != nil { volumeRow }
            tabs
        }
        .padding(.horizontal, 20)
        .padding(.top, model.hasNotch ? 8 : 18)
        .padding(.bottom, 16)
    }

    @ViewBuilder private var pane: some View {
        switch model.tab {
        case .lyrics: LyricsList(model: model)
        case .search: SearchTab(model: model)
        case .playlists: PlaylistsTab(model: model)
        case .upNext: UpNextTab(model: model)
        case .saved: SavedTab(model: model)
        case .save: SaveTab(model: model)
        case .none: EmptyView()
        }
    }

    private func share() {
        let line = model.currentLine ?? model.lines.first
        let ok = ShareCard.make(cover: model.artwork, line: line, title: model.title, artist: model.artist)
        model.flash = ok ? "Lyric card copied · paste it anywhere" : "Couldn't make the card"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak model] in model?.flash = nil }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            if !showsVideo { GlowingArt(image: model.artwork, size: 72, corner: 16, tint: model.accent) }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title.isEmpty ? "Nothing playing" : model.title)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(model.artist.isEmpty ? (model.title.isEmpty ? "Press ▶︎ to play" : "") : model.artist)
                    .font(.system(size: 12.5)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1)
                Text(model.flash ?? model.app.uppercased())
                    .font(.system(size: 9, weight: .semibold)).tracking(model.flash == nil ? 0.8 : 0)
                    .foregroundStyle(Color.white.opacity(model.flash == nil ? 0.3 : 0.75))
                    .padding(.top, 2)
                    .animation(.easeOut(duration: 0.2), value: model.flash)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 14) {
                HStack(spacing: 2) {
                    IconButton(symbol: "text.badge.plus", size: 12, active: model.tab == .save) {
                        model.tab = model.tab == .save ? .none : .save
                        if model.tab == .save { model.loadSaveTargets() }
                    }
                    .help("Save to playlist")
                    if model.canOpenInYouTube && model.app == "YouTube" {
                        IconButton(symbol: "arrow.up.forward.app", size: 11) { model.openInYouTube() }
                            .help("Open in YouTube")
                        IconButton(symbol: "xmark.circle", size: 11) { model.closeYouTube() }
                            .help("Close YouTube (back to Music / Spotify)")
                    }
                    if !model.lines.isEmpty {
                        IconButton(symbol: "arrow.up.left.and.arrow.down.right", size: 11) { model.fullScreen() }
                            .help("Full-screen lyrics")
                    }
                    IconButton(symbol: "square.and.arrow.up", size: 12) { share() }
                        .help("Share this lyric")
                    IconButton(symbol: "chevron.up", size: 11) { model.close() }
                        .help("Close (Esc)")
                }
                if !model.title.isEmpty {
                    IconButton(symbol: model.currentSaved ? "heart.fill" : "heart", size: 13, active: model.currentSaved, tint: model.accent) {
                        model.toggleSaved()
                    }
                    .help(model.currentSaved ? "Remove from Saved" : "Save (to your Saved list)")
                }
                MiniBars(meter: model.meter, color: model.accent, height: 16)
            }
        }
    }

    private func scrubber(now: Double) -> some View {
        VStack(spacing: 4) {
            ThinSlider(value: model.duration > 0 ? now / model.duration : 0,
                       colors: Array(model.colors.prefix(2)), enabled: model.canSeek) { f in
                model.seek(f * model.duration)
            }
            HStack {
                Text(timeString(now))
                Spacer()
                Text(model.duration > 0 ? "-" + timeString(model.duration - now) : "")
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.4))
        }
        .opacity(model.duration > 0 ? 1 : 0.4)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            if let e = model.extras {
                IconButton(symbol: "shuffle", size: 13, active: e.shuffle, tint: model.accent) {
                    model.extras?.shuffle.toggle()
                    model.send(.toggleShuffle)
                }
            } else {
                Color.clear.frame(width: 31, height: 1)
            }
            Spacer()
            IconButton(symbol: "backward.fill", size: 18) { model.send(.previous) }
            Spacer().frame(width: 18)
            IconButton(symbol: model.isPlaying ? "pause.fill" : "play.fill", size: 26) {
                model.position = model.time(at: Date())
                model.positionAt = Date()
                model.isPlaying.toggle()
                model.send(.playPause)
            }
            Spacer().frame(width: 18)
            IconButton(symbol: "forward.fill", size: 18) { model.send(.next) }
            Spacer()
            if let e = model.extras {
                IconButton(symbol: e.repeatMode == "one" ? "repeat.1" : "repeat", size: 13,
                           active: e.repeatMode != "off", tint: model.accent) {
                    let next = ["off": "all", "all": model.app == "Spotify" ? "off" : "one", "one": "off"]
                    model.extras?.repeatMode = next[e.repeatMode] ?? "off"
                    model.send(.cycleRepeat)
                }
            } else {
                Color.clear.frame(width: 31, height: 1)
            }
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.system(size: 9, weight: .semibold))
            ThinSlider(value: model.volume, colors: [Color.white.opacity(0.75), Color.white.opacity(0.75)],
                       onChange: { f in model.volume = f },
                       onEnd: { f in
                           model.volume = f
                           model.send(.setVolume(Int((f * 100).rounded())))
                       })
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(Color.white.opacity(0.4))
    }

    private var tabs: some View {
        HStack(spacing: 6) {
            chip("Lyrics", "quote.bubble", .lyrics)
            Button { model.enterSearch() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 9.5, weight: .semibold))
                    Text("Search").font(.system(size: 11, weight: .medium)).fixedSize()
                }
                .foregroundStyle(Color.white.opacity(0.55))
                .padding(.horizontal, 10).frame(height: 24)
                .background(Capsule().fill(Color.white.opacity(0.05)))
                .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            if model.app == "Music" { chip("Playlists", "music.note.list", .playlists) }
            chip("", "heart", .saved).help("Saved")
            chip("", "list.bullet", .upNext).help("Up Next and suggestions")
            Spacer(minLength: 0)
        }
    }

    private func chip(_ title: String, _ symbol: String, _ tab: PanelModel.Tab) -> some View {
        let on = model.tab == tab
        return Button {
            model.tab = on ? .none : tab
            if tab == .playlists && !on { model.loadPlaylists() }
            if tab == .upNext && !on { model.loadSuggestions() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                if !title.isEmpty { Text(title).font(.system(size: 11, weight: .medium)).fixedSize() }
            }
            .foregroundStyle(Color.white.opacity(on ? 0.95 : 0.55))
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(Color.white.opacity(on ? 0.14 : 0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

// MARK: - Search bar (the notch widens sideways)

struct SearchBarView: View {
    @ObservedObject var model: PanelModel
    @FocusState private var focused: Bool
    private let wing: CGFloat = 235

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white.opacity(0.5))
                    TextField("Search \(model.source.rawValue)", text: $model.query)
                        .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(.white)
                        .focused($focused)
                        .onSubmit { if let first = model.results.first { model.playResult(first) } }
                    if model.searching { ProgressView().controlSize(.small).scaleEffect(0.55) }
                }
                .padding(.leading, 16).padding(.trailing, 8)
                .frame(width: wing)
                Color.clear.frame(width: model.notch.width)
                HStack(spacing: 2) {
                    ForEach(PanelModel.Source.allCases) { s in
                        let on = model.source == s
                        Button {
                            model.source = s
                            model.results = []
                            model.openChart = nil
                            model.chartMatches = []
                            model.sourceChanged(s)
                            if model.showCharts { model.loadChartList(s) }
                        } label: {
                            Text(s.rawValue).font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(on ? 0.95 : 0.45))
                                .padding(.horizontal, 8).frame(height: 20)
                                .background(Capsule().fill(Color.white.opacity(on ? 0.14 : 0)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    IconButton(symbol: "chart.line.uptrend.xyaxis", size: 10, active: model.showCharts, tint: .white) {
                        model.showCharts.toggle()
                        model.openChart = nil
                        if model.showCharts { model.loadChartList(model.source) }
                    }
                    .help("Charts")
                    IconButton(symbol: "xmark", size: 9) { model.close() }
                }
                .padding(.trailing, 6)
                .frame(width: wing)
            }
            .frame(height: max(model.notch.height, 34))

            if let notice = model.notice {
                Text(notice).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1).padding(.horizontal, 16).padding(.bottom, 6)
                    .transition(.opacity)
            }
            if model.showCharts {
                ChartsPane(model: model)
                    .frame(height: 250)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .blurFade))
            }
            if !model.showCharts && !model.results.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(model.results) { r in
                            ResultRow(title: r.title,
                                      subtitle: [r.artist, r.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                                      symbol: r.kind == .youtube ? "play.rectangle" : "music.note", art: r.art,
                                      accessory: "plus", accessoryAction: { model.enqueue(r) }) {
                                model.playResult(r)
                                model.close()
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .frame(height: min(320, CGFloat(model.results.count) * 46))
                .padding(.bottom, 10)
                .transition(.opacity.combined(with: .blurFade))
            }
        }
        .frame(width: model.notch.width + 2 * wing)
        .modifier(PanelBackground(hasNotch: model.hasNotch, radius: model.results.isEmpty && !model.showCharts ? 12 : 22))
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.results.isEmpty)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: model.openChart)
        .task(id: model.query + model.source.rawValue) {
            let q = model.query.trimmingCharacters(in: .whitespaces)
            model.chartMatches = []
            if !q.isEmpty { model.openChart = nil }
            guard !q.isEmpty else { model.results = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled {
                model.search(q, model.source)
                if model.showCharts { model.searchCharts(q, model.source) }
            }
        }
        .onAppear {
            model.requestKeyboard()
            DispatchQueue.main.async { focused = true }
        }
    }
}

/// Charts inside Search: the app's charts on the left, songs on the right.
/// Typing filters the charts (and finds more online) and shows matching songs.
struct ChartsPane: View {
    @ObservedObject var model: PanelModel

    private var charts: [ChartRef] {
        let q = model.query.trimmingCharacters(in: .whitespaces)
        let local = q.isEmpty ? model.chartList : model.chartList.filter { $0.name.localizedCaseInsensitiveContains(q) }
        var seen = Set(local.map(\.id))
        return local + model.chartMatches.filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 1) {
                    ListLabel(text: "Charts · \(model.source.rawValue)")
                    ForEach(charts) { c in
                        ResultRow(title: c.name, subtitle: c.detail, symbol: model.openChart == c ? "waveform" : "chart.bar.fill") {
                            model.openChartSongs(c)
                        }
                    }
                    if charts.isEmpty {
                        Text(model.listsLoading ? "Loading charts…" : "No charts match")
                            .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.35))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 30)
                    }
                }
            }
            .frame(width: 250)
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1).padding(.vertical, 6).padding(.horizontal, 8)
            songs.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .id(model.openChart?.id ?? "results")
                .transition(.opacity.combined(with: .offset(x: -12)).combined(with: .blurFade))
        }
    }

    @ViewBuilder private var songs: some View {
        if let c = model.openChart {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(c.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    if !model.charts.isEmpty {
                        Button { model.playAll(model.charts) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill").font(.system(size: 9, weight: .bold))
                                Text("Play").font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(.black).padding(.horizontal, 10).frame(height: 22)
                            .background(Capsule().fill(Color.white.opacity(0.9))).contentShape(Capsule())
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(.horizontal, 6).padding(.top, 2)
                list(model.charts, numbered: true,
                     empty: model.listsLoading ? "Loading songs…" : "Couldn't load this chart")
            }
        } else if !model.results.isEmpty {
            VStack(spacing: 0) {
                ListLabel(text: "Songs")
                list(model.results, numbered: false, empty: "")
            }
        } else {
            Text("Pick a chart, or type to search songs and charts")
                .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.35))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func list(_ items: [SearchResult], numbered: Bool, empty: String) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 1) {
                if items.isEmpty {
                    Text(empty).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.35))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 30)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { i, r in
                    ResultRow(title: numbered ? "\(i + 1)  \(r.title)" : r.title,
                              subtitle: [r.artist, r.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                              symbol: r.kind == .youtube ? "play.rectangle" : "music.note", art: r.art,
                              accessory: "plus", accessoryAction: { model.enqueue(r) }) { model.playResult(r) }
                }
            }
        }
    }
}

/// Save the playing song to one of your playlists (Music or YouTube).
final class SaveForm: ObservableObject {
    @Published var newName = ""
    @Published var naming = false
}

struct SaveTab: View {
    @ObservedObject var model: PanelModel
    @StateObject private var form = SaveForm()

    var body: some View {
        VStack(spacing: 4) {
            ListLabel(text: "Save to playlist")
            if let note = model.saveNote {
                Text(note).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.45))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 1) {
                    if !model.saveTargets.isEmpty || model.saveNote == nil {
                        if form.naming {
                            HStack(spacing: 6) {
                                TextField("New playlist name", text: $form.newName)
                                    .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(.white)
                                    .onSubmit(create)
                                IconButton(symbol: "checkmark", size: 10) { create() }
                            }
                            .padding(.horizontal, 8).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08)))
                        } else {
                            ResultRow(title: "New playlist…", subtitle: nil, symbol: "plus") {
                                form.naming = true
                                model.requestKeyboard()
                            }
                        }
                    }
                    ForEach(model.saveTargets) { t in
                        ResultRow(title: t.name, subtitle: nil, symbol: t.contains ? "checkmark" : "music.note.list") {
                            model.saveTo(t)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func create() {
        let n = form.newName.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        model.saveToNew(n)
        form.newName = ""
        form.naming = false
    }
}

// MARK: - Tabs

struct LyricsList: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        if model.lines.isEmpty {
            Text("No synced lyrics for this song")
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.4))
                .frame(maxWidth: .infinity).frame(height: 60)
        } else {
          VStack(spacing: 4) {
            if model.canShowMeaning {
                HStack(spacing: 6) {
                    Button { model.showMeaning.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "character.book.closed").font(.system(size: 9.5, weight: .semibold))
                            Text("Meaning").font(.system(size: 10.5, weight: .medium)).fixedSize()
                        }
                        .foregroundStyle(Color.white.opacity(model.showMeaning ? 0.95 : 0.5))
                        .padding(.horizontal, 9).frame(height: 20)
                        .background(Capsule().fill(Color.white.opacity(model.showMeaning ? 0.14 : 0.05)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .help("English meaning under each line (translated on your Mac)")
                    if model.showMeaning, let note = model.meaningNote {
                        Text(note).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.4)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        ForEach(model.lines.indices, id: \.self) { i in
                            let cur = model.lineIndex ?? -1
                            Button {
                                model.seek(model.lines[i].time)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.lines[i].text)
                                        .font(.system(size: i == cur ? 15.5 : 14, weight: .semibold))
                                        .foregroundStyle(i == cur ? Color.white : Color.white.opacity(i < cur ? 0.28 : 0.45))
                                    if model.showMeaning, model.meanings.indices.contains(i), !model.meanings[i].isEmpty,
                                       model.meanings[i].lowercased() != model.lines[i].text.lowercased() {
                                        Text(model.meanings[i])
                                            .font(.system(size: 11.5, weight: .regular).italic())
                                            .foregroundStyle(Color.white.opacity(i == cur ? 0.6 : 0.3))
                                    }
                                }
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!model.canSeek)
                            .id(i)
                        }
                    }
                    .padding(.vertical, 70)
                    .animation(.easeOut(duration: 0.25), value: model.lineIndex)
                }
                .frame(maxHeight: .infinity)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                             .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .onAppear { if let i = model.lineIndex { proxy.scrollTo(i, anchor: .center) } }
                .onChange(of: model.lineIndex) { _, i in
                    guard let i else { return }
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) { proxy.scrollTo(i, anchor: .center) }
                }
            }
          }
        }
    }
}

struct SearchTab: View {
    @ObservedObject var model: PanelModel
    @FocusState private var focused: Bool

    private var hint: String {
        switch model.source {
        case .music: return model.notice ?? "Plays in your Music app · songs you don't have open in Music"
        case .youtube: return model.notice ?? (BrowserMusic.hasKey ? "Plays here in the notch"
                                                  : "Opens in your browser · add a YouTube key in Settings to play here")
        case .spotify: return model.notice ?? "Opens the song in Spotify"
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(PanelModel.Source.allCases) { s in
                    let on = model.source == s
                    Button {
                        model.source = s
                        model.results = []
                    } label: {
                        Text(s.rawValue).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.white.opacity(on ? 0.95 : 0.45))
                            .padding(.horizontal, 10).frame(height: 22)
                            .background(Capsule().fill(Color.white.opacity(on ? 0.14 : 0)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if model.source == .music {
                    Button { model.openAppleMusic() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.2x2").font(.system(size: 9.5, weight: .semibold))
                            Text("Open Music").font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundStyle(Color.white.opacity(0.6))
                        .padding(.horizontal, 9).frame(height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
                TextField("Search \(model.source.rawValue)", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { if let first = model.results.first { model.playResult(first) } }
                if model.searching { ProgressView().controlSize(.small).scaleEffect(0.6) }
            }
            .padding(.horizontal, 11)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white.opacity(0.08)))

            if !model.results.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(model.results) { r in
                            ResultRow(title: r.title,
                                      subtitle: [r.artist, r.detail].filter { !$0.isEmpty }.joined(separator: " · "),
                                      symbol: r.kind == .youtube ? "play.rectangle" : "music.note", art: r.art) {
                                model.playResult(r)
                            }
                        }
                    }
                }
                .frame(height: min(260, CGFloat(model.results.count) * 46))
            } else if !model.query.trimmingCharacters(in: .whitespaces).isEmpty && !model.searching {
                Text("No results").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.35)).padding(.vertical, 6)
            }
            Text(hint).font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.28))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: model.query + model.source.rawValue) {
            let q = model.query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { model.results = []; return }
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { model.search(q, model.source) }
        }
        .onAppear {
            model.requestKeyboard()
            DispatchQueue.main.async { focused = true }
        }
    }
}

struct PlaylistsTab: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        if let name = model.openPlaylist {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    IconButton(symbol: "chevron.left", size: 11) {
                        model.openPlaylist = nil
                        model.playlistTracks = []
                    }
                    Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    pill("Play", "play.fill") { model.send(.playPlaylistInOrder(name)) }
                    pill("Shuffle", "shuffle") { model.send(.shufflePlaylist(name)) }
                }
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(model.playlistTracks) { t in
                            ResultRow(title: t.title, subtitle: t.artist, symbol: "music.note") { model.send(.playInPlaylist(name, t.id)) }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        } else if model.playlists.isEmpty {
            Text("No playlists in Music yet")
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.4))
                .frame(maxWidth: .infinity).frame(height: 50)
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(model.playlists, id: \.self) { name in
                        ResultRow(title: name, subtitle: nil, symbol: "music.note.list", art: nil) {
                            model.openPlaylist = name
                            model.loadPlaylistTracks(name)
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func pill(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                Text(title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.black)
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Color.white.opacity(0.9)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// Small grey section label inside a list.
private struct ListLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 9.5, weight: .semibold)).tracking(0.8)
            .foregroundStyle(Color.white.opacity(0.35))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).padding(.top, 4)
    }
}

private func rowSubtitle(_ r: SearchResult) -> String {
    [r.artist, r.detail].filter { !$0.isEmpty }.joined(separator: " · ")
}

/// Saved: songs from any app, kept on this Mac. Each plays from where it came from.
struct SavedTab: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 2) {
                HStack {
                    ListLabel(text: "Saved")
                    Spacer()
                    if !model.saved.isEmpty {
                        Button { model.playAll(model.saved) } label: {
                            Text("Play all").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.white.opacity(0.6))
                        }
                        .buttonStyle(PressStyle())
                        .padding(.trailing, 6)
                    }
                }
                if model.saved.isEmpty {
                    Text("Tap ♡ on any song to keep it here")
                        .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.35))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 30)
                }
                ForEach(model.saved) { r in
                    ResultRow(title: r.title, subtitle: rowSubtitle(r), symbol: "music.note", art: r.art,
                              accessory: "xmark", accessoryAction: { model.removeSaved(r) }) { model.playResult(r) }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

/// Up Next: the notch's queue, then suggestions from the app that's playing.
struct UpNextTab: View {
    @ObservedObject var model: PanelModel
    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 2) {
                if !model.queue.isEmpty {
                    ListLabel(text: "Queue")
                    ForEach(model.queue) { r in
                        ResultRow(title: r.title, subtitle: rowSubtitle(r), symbol: "music.note", art: r.art,
                                  accessory: "xmark", accessoryAction: { model.dequeue(r) }) { model.playResult(r) }
                    }
                }
                ListLabel(text: "Suggested")
                if model.suggestions.isEmpty {
                    Text(model.listsLoading ? "Finding songs…" : "Nothing to suggest yet")
                        .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.35))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6).frame(height: 30)
                }
                ForEach(model.suggestions) { r in
                    ResultRow(title: r.title, subtitle: rowSubtitle(r), symbol: "music.note", art: r.art,
                              accessory: "plus", accessoryAction: { model.enqueue(r) }) { model.playResult(r) }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct ResultRow: View {
    let title: String
    let subtitle: String?
    let symbol: String
    var art: URL? = nil
    /// A small trailing button (e.g. add to queue, remove), shown on hover.
    var accessory: String? = nil
    var accessoryAction: () -> Void = {}
    let action: () -> Void
    @StateObject private var ui = ViewFlags()
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07))
                    if let art {
                        AsyncImage(url: art) { img in img.resizable().aspectRatio(contentMode: .fill) } placeholder: { Color.clear }
                    } else {
                        Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.white.opacity(0.45))
                    }
                    if ui.hover {
                        Color.black.opacity(0.45)
                        Image(systemName: "play.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: subtitle == nil ? 28 : 36, height: subtitle == nil ? 28 : 36)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.white.opacity(0.92)).lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.45)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let accessory {
                    Button(action: accessoryAction) {
                        Image(systemName: accessory).font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color.white.opacity(ui.hover ? 0.85 : 0.3))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Color.white.opacity(ui.hover ? 0.1 : 0)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(ui.hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { ui.hover = $0 }
    }
}

// MARK: - Window

/// Buttons work on the first click even though the panel never activates the app.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PanelWindow: NSPanel {
    var onEscape: () -> Void = {}
    /// Where the visible panel is, in window coordinates; clicks elsewhere close it.
    var contentRect: () -> CGRect = { .infinite }
    var onClickOutside: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { NSLog("MR click at \(e.locationInWindow) content \(contentRect())") }
        // Only a click clearly outside the panel closes it (a generous margin, so a
        // panel that is still growing never swallows a click meant for it).
        if e.type == .leftMouseDown || e.type == .rightMouseDown, !contentRect().insetBy(dx: -28, dy: -28).contains(e.locationInWindow) {
            onClickOutside()
            return
        }
        super.sendEvent(e)
    }
    // macOS keeps panels below the menu bar; this one belongs in the notch.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// Hosts the island, peek and player in one borderless, non-activating panel
/// that hangs from the notch. Non-activating means clicking it never pulls
/// you out of a full-screen app.
final class NotchPanel {
    let model = PanelModel()
    private var window: PanelWindow?
    private var outsideMonitor: Any?
    private var topY: CGFloat = 0
    private var midX: CGFloat = 0
    private var collapseTimer: Timer?
    // The window never changes size: only the content inside animates, so the
    // panel can't end up half open. Transparent areas let clicks through.
    private let width: CGFloat = 780 // room for the widest view (the search bar)
    private let height: CGFloat = 760
    private var contentSize = CGSize(width: 1, height: 1)
    private var measurer: NSHostingController<PanelContent>?
    private var subs: Set<AnyCancellable> = []

    var isExpanded: Bool { model.mode == .expanded || model.mode == .search }
    /// True when something hangs below the notch (where the lyrics strip lives).
    var coversBelowNotch: Bool { model.mode == .toast || model.mode == .expanded || model.mode == .search }

    init() {
        model.hoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        model.requestKeyboard = { [weak self] in self?.focus() }
        // Re-measure whenever something that changes the panel's size changes.
        let m = model
        let changes: [AnyPublisher<Void, Never>] = [
            m.$mode.map { _ in () }.eraseToAnyPublisher(),
            m.$tab.map { _ in () }.eraseToAnyPublisher(),
            m.$results.map { _ in () }.eraseToAnyPublisher(),
            m.$playlists.map { _ in () }.eraseToAnyPublisher(),
            m.$playlistTracks.map { _ in () }.eraseToAnyPublisher(),
            m.$openPlaylist.map { _ in () }.eraseToAnyPublisher(),
            m.$lines.map { $0.isEmpty }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            m.$extras.map { $0 == nil }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            m.$searching.map { _ in () }.eraseToAnyPublisher(),
            m.$queue.map { _ in () }.eraseToAnyPublisher(),
            m.$suggestions.map { _ in () }.eraseToAnyPublisher(),
            m.$charts.map { _ in () }.eraseToAnyPublisher(),
            m.$showCharts.map { _ in () }.eraseToAnyPublisher(),
            m.$openChart.map { _ in () }.eraseToAnyPublisher(),
            m.$notice.map { _ in () }.eraseToAnyPublisher(),
            m.$flash.map { _ in () }.eraseToAnyPublisher(),
            m.$source.map { _ in () }.eraseToAnyPublisher(),
            m.$query.map { $0.isEmpty }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            m.$notch.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(15), scheduler: RunLoop.main) // after the change has landed
            .sink { [weak self] in self?.remeasure() }
            .store(in: &subs)
    }

    func attach(to screen: NSScreen) {
        detach()
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            model.notch = CGSize(width: f.width - l.width - r.width, height: screen.safeAreaInsets.top)
            topY = f.maxY
        } else {
            model.notch = .zero
            topY = screen.visibleFrame.maxY - 6
        }
        midX = f.midX
        let win = PanelWindow(contentRect: CGRect(x: midX - width / 2, y: topY - height, width: width, height: height),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.isFloatingPanel = true // (this resets the level, so set the level after it)
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) // above the menu bar
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        win.hidesOnDeactivate = false
        win.becomesKeyOnlyIfNeeded = true
        win.ignoresMouseEvents = true
        win.animationBehavior = .none
        win.appearance = NSAppearance(named: .darkAqua)
        win.onEscape = { [weak self] in self?.onOutsideClick?() }
        win.onClickOutside = { [weak self] in self?.onOutsideClick?() }
        win.contentRect = { [weak self] in
            guard let self else { return .zero }
            let s = self.contentSize
            return CGRect(x: (self.width - s.width) / 2, y: self.height - s.height, width: s.width, height: s.height)
        }
        let host = FirstClickHostingView(rootView: PanelRoot(model: model))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.autoresizingMask = [.width, .height]
        win.contentView = host
        win.orderFrontRegardless()
        window = win
        remeasure()
    }

    private func remeasure() {
        let hc = measurer ?? NSHostingController(rootView: PanelContent(model: model))
        measurer = hc
        contentSized(hc.sizeThatFits(in: CGSize(width: width, height: 2000)))
    }

    func detach() {
        stopOutsideMonitor()
        collapseTimer?.invalidate()
        window?.close()
        window = nil
    }

    func set(_ mode: PanelModel.Mode) {
        guard model.mode != mode else { return }
        if mode != .expanded && mode != .search {
            model.tab = .none
            model.query = ""
            collapseTimer?.invalidate()
        }
        model.mode = mode
        remeasure() // know the new size right away, not after the next layout
        window?.ignoresMouseEvents = mode != .expanded && mode != .search
        if mode == .expanded || mode == .search {
            startOutsideMonitor()
        } else {
            stopOutsideMonitor()
            if let w = window, w.isKeyWindow { w.orderOut(nil); w.orderFrontRegardless() } // hand the keyboard back
        }
    }

    private var shrinkWork: DispatchWorkItem?
    private func contentSized(_ size: CGSize) {
        let new = CGSize(width: ceil(size.width), height: min(height, ceil(size.height) + 2))
        shrinkWork?.cancel()
        if new.width >= contentSize.width && new.height >= contentSize.height {
            contentSize = new
        } else { // shrink the click area once the closing animation is done
            contentSize = CGSize(width: max(new.width, contentSize.width), height: max(new.height, contentSize.height))
            let w = DispatchWorkItem { [weak self] in self?.contentSize = new }
            shrinkWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: w)
        }
    }

    private func startOutsideMonitor() {
        guard outsideMonitor == nil else { return }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.onOutsideClick?()
        }
    }

    /// Set by the app: what to fall back to when the panel closes.
    var onOutsideClick: (() -> Void)?

    private func stopOutsideMonitor() {
        if let m = outsideMonitor { NSEvent.removeMonitor(m) }
        outsideMonitor = nil
    }

    /// Set by the app: the pointer entered or left the open panel.
    var onPointer: ((Bool) -> Void)?

    private func hoverChanged(_ inside: Bool) {
        collapseTimer?.invalidate()
        collapseTimer = nil
        onPointer?(inside)
        // Closing is explicit (click outside, Esc, or the notch again): a panel
        // that shuts itself when the pointer wanders felt glitchy.
    }

    /// Whether the pointer is over the visible panel right now.
    var pointerInside: Bool {
        guard let w = window else { return false }
        let r = CGRect(x: w.frame.minX + (width - contentSize.width) / 2, y: w.frame.maxY - contentSize.height,
                       width: contentSize.width, height: contentSize.height)
        return r.contains(NSEvent.mouseLocation)
    }

    /// Give the search field the keyboard.
    func focus() {
        window?.makeKey()
    }
}

// MARK: - Notch hotspot

/// An invisible patch over the notch (and the island beside it) that catches
/// clicks, two-finger swipes and scrolls.
final class NotchHotspot {
    private var window: NSPanel?
    private var notchRect = CGRect.zero
    private var screenFrame = CGRect.zero
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }    // pointer entered or left the notch
    var onSwipe: (Int) -> Void = { _ in }     // +1 next, -1 previous
    var onScroll: (CGFloat) -> Void = { _ in } // vertical, for volume

    func attach(to screen: NSScreen) {
        detach()
        guard screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea else { return }
        screenFrame = screen.frame
        let w = screen.frame.width - l.width - r.width, h = screen.safeAreaInsets.top
        notchRect = CGRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h)
        let win = NotchWindow(contentRect: notchRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        win.hidesOnDeactivate = false
        win.animationBehavior = .none
        let view = HotspotView(frame: CGRect(origin: .zero, size: notchRect.size))
        view.autoresizingMask = [.width, .height]
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.01).cgColor // invisible, but catches the pointer
        view.onClick = { [weak self] in self?.onClick() }
        view.onHover = { [weak self] inside in self?.onHover(inside) }
        view.onSwipe = { [weak self] d in self?.onSwipe(d) }
        view.onScroll = { [weak self] d in self?.onScroll(d) }
        win.contentView = view
        win.orderFrontRegardless()
        window = win
    }

    var pointerInside: Bool { window?.frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) ?? false }

    /// Cover the island's wings too while it is showing, and only then.
    func setWide(_ wide: Bool) {
        guard let win = window else { return }
        let r = wide ? notchRect.insetBy(dx: -44, dy: 0) : notchRect
        if win.frame != r { win.setFrame(r, display: false) }
    }

    func detach() {
        window?.close()
        window = nil
    }
}

/// A panel that may sit over the menu bar and notch.
private final class NotchWindow: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class HotspotView: NSView {
    var onClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    var onSwipe: (Int) -> Void = { _ in }
    var onScroll: (CGFloat) -> Void = { _ in }
    private var swipe: CGFloat = 0
    private var fired = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }

    override func scrollWheel(with e: NSEvent) {
        if e.phase == .began || e.phase == .mayBegin { swipe = 0; fired = false }
        if abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) {
            swipe += e.scrollingDeltaX
            if !fired && abs(swipe) > 45 {
                fired = true
                onSwipe(swipe < 0 ? 1 : -1)
            }
        } else if e.scrollingDeltaY != 0 && e.momentumPhase == [] {
            onScroll(e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 8)
        }
        if e.phase == .ended || e.phase == .cancelled { swipe = 0; fired = false }
    }
}

/// Fades through a soft blur, so things melt in rather than pop.
struct BlurFade: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

extension AnyTransition {
    static var blurFade: AnyTransition { .modifier(active: BlurFade(radius: 8), identity: BlurFade(radius: 0)) }
}

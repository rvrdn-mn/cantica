import AppKit
import SwiftUI
import ServiceManagement

/// What the Settings and Setup windows show and change. The app fills in the
/// actions; plain settings go straight to `Settings`.
final class PrefsModel: ObservableObject {
    let settings = Settings.shared

    // Set by the app.
    var lyricOffset: () -> Double = { 0 }
    var nudgeLyrics: (Double) -> Void = { _ in }
    var spotifyConnected: () -> Bool = { false }
    var connectSpotify: () -> Void = {}
    var disconnectSpotify: () -> Void = {}
    var runSelfTest: () -> Void = {}
    var testGlow: () -> Void = {}
    var fullScreenLyrics: () -> Void = {}
    var allowPlayers: () -> Void = {}
    var allowAudio: () -> Void = {}
    var allowKeys: () -> Void = {}
    var openSetup: () -> Void = {}
    var openSettings: () -> Void = {}
    var finishSetup: () -> Void = {}

    // Setup rows: nil = not known yet.
    @Published var playersAllowed: Bool?
    @Published var audioAllowed: Bool?
    @Published var keysAllowed: Bool?
    @Published var playersNote = ""

    func refresh() { objectWillChange.send() }

    /// A two-way switch for one setting.
    func flag(_ key: ReferenceWritableKeyPath<Settings, Bool>) -> Binding<Bool> {
        Binding(get: { self.settings[keyPath: key] }, set: { self.settings[keyPath: key] = $0; self.refresh() })
    }
    func pick<T>(_ key: ReferenceWritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: key] }, set: { self.settings[keyPath: key] = $0; self.refresh() })
    }

    var openAtLogin: Binding<Bool> {
        Binding(get: { SMAppService.mainApp.status == .enabled }, set: { on in
            if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
            self.refresh()
        })
    }
    var glowOn: Binding<Bool> {
        Binding(get: { self.settings.edge == .notch }, set: { self.settings.edge = $0 ? .notch : .off; self.refresh() })
    }
    var reactToAll: Binding<Bool> {
        Binding(get: { !self.settings.musicOnly }, set: { self.settings.musicOnly = !$0; self.refresh() })
    }
}

// MARK: Settings window

struct SettingsView: View {
    @ObservedObject var model: PrefsModel

    var body: some View {
        Form {
            Section("Notch") {
                Toggle("Close the open notch by itself", isOn: model.flag(\.autoClose))
                    .help("After 8 s away from it (20 s in Search). Off: it stays open until you close it.")
                Toggle("Album art and levels at the notch", isOn: model.flag(\.island))
                Toggle("Announce new songs", isOn: model.flag(\.peek))
                Toggle("Glow around the notch", isOn: model.glowOn)
                if model.settings.edge == .notch {
                    Picker("Glow strength", selection: model.pick(\.strength)) {
                        ForEach(GlowStrength.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Glow colours", selection: model.pick(\.theme)) {
                        ForEach(Theme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Toggle("Glow for all sounds, not only music", isOn: model.reactToAll)
                }
            }
            Section("Lyrics") {
                Picker("Show lyrics", selection: model.pick(\.lyrics)) {
                    ForEach(LyricsPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Other scripts in English letters", isOn: model.flag(\.romanLyrics))
                HStack {
                    Text("Timing")
                    Spacer()
                    Text(String(format: "%+.2f s", model.lyricOffset())).monospacedDigit().foregroundStyle(.secondary)
                    Button("Earlier") { model.nudgeLyrics(+0.25); model.refresh() }
                    Button("Later") { model.nudgeLyrics(-0.25); model.refresh() }
                    if model.lyricOffset() != 0 {
                        Button("Reset") { model.nudgeLyrics(-model.lyricOffset()); model.refresh() }
                    }
                }
                Button("Full-screen lyrics") { model.fullScreenLyrics() }
            }
            Section("Lock screen") {
                if LockScreen.isAvailable {
                    Picker("While music plays", selection: model.pick(\.lockStyle)) {
                        Text("Album and stars").tag(LockStyle.scene)
                        Text("Off").tag(LockStyle.off)
                    }
                    Toggle("Keep the screen on while playing", isOn: model.flag(\.keepScreenOn))
                        .disabled(model.settings.lockStyle == .off)
                } else {
                    Text("Not supported on this version of macOS").foregroundStyle(.secondary)
                }
            }
            Section("Shortcuts") {
                Toggle("⌃⌥Space opens and closes the player", isOn: model.flag(\.hotkey))
                Toggle("⌥Space opens Search", isOn: model.flag(\.searchShortcut))
                Text("On the notch: swipe to skip, scroll for volume.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Accounts") {
                HStack {
                    Text("Spotify")
                    Spacer()
                    if model.spotifyConnected() {
                        Button("Disconnect") { model.disconnectSpotify(); model.refresh() }
                    } else {
                        Button("Connect…") { model.connectSpotify() }
                    }
                }
                Toggle("Read YouTube tabs directly (asks your browser's permission)", isOn: model.flag(\.youtube))
                    .help("Not needed: YouTube playing in any browser already shows in the notch. This reads the tab itself, a little more exactly.")
                Picker("YouTube when the notch closes", selection: model.pick(\.youTubeWhenHidden)) {
                    ForEach(YouTubeWhenHidden.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SecureField("YouTube API key (optional)", text: model.pick(\.youTubeAPIKey))
                    .help("Your own free key from Google Cloud (YouTube Data API v3). With it, YouTube results show and play in the notch.")
                HStack {
                    Text("With a free key, YouTube search shows in the notch (about 100 searches a day). Without one, YouTube searches open in your browser.")
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Link("Get a key", destination: URL(string: "https://github.com/rvrdn-mn/cantica#youtube-key-free-about-3-minutes-once")!)
                }
            }
            Section("General") {
                Toggle("Open at login", isOn: model.openAtLogin)
                Toggle("Quiet during calls", isOn: model.flag(\.quietDuringCalls))
                    .help("Hides the notch extras and lowers the music while the microphone is in use.")
                Toggle("Keep a troubleshooting log", isOn: model.flag(\.troubleshootingLog))
                    .help("Saves a log on this Mac (~/Library/Logs/Cantica.log) to attach to a bug report. It includes song titles and is never uploaded. Turning it off deletes it.")
                HStack {
                    Button("Setup…") { model.openSetup() }
                    Button("Test the glow") { model.testGlow() }
                    Spacer()
                    // Developer only: the self-test takes over Music and plays songs.
                    // defaults write com.rvrdn.cantica developerTools -bool YES
                    if UserDefaults.standard.bool(forKey: "developerTools") {
                        Button("Run self-test") { model.runSelfTest() }
                            .help("Goes through every feature on mute and shows a pass/fail list.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 420, idealHeight: 620)
    }
}

// MARK: Setup window

struct SetupView: View {
    @ObservedObject var model: PrefsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "sparkles").font(.system(size: 26, weight: .medium)).foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Cantica").font(.title2.weight(.semibold))
                    Text("Your music, lyrics and controls in the notch.").foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                row("Control Music and Spotify", model.playersNote.isEmpty ? "Read the song and play, pause and skip." : model.playersNote,
                    model.playersAllowed, "Allow") { model.allowPlayers() }
                Divider()
                row("Hear the music", "Moves the sound bars and glow with the beat.", model.audioAllowed, "Allow") { model.allowAudio() }
                Divider()
                row("Keyboard Next key (optional)", "Lets your keyboard's Next key play the notch's queue.", model.keysAllowed, "Allow") {
                    model.allowKeys()
                }
            }
            .padding(.horizontal, 14)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            VStack(alignment: .leading, spacing: 4) {
                Label("Point at the notch to open the player, or press ⌃⌥Space.", systemImage: "cursorarrow.motionlines")
                Label("Press ⌥Space to search from anywhere.", systemImage: "magnifyingglass")
                Label("Everything else is in Settings (menu bar ✦).", systemImage: "gearshape")
            }
            .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Settings…") { model.openSettings() }
                Spacer()
                Button("Done") { model.finishSetup() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func row(_ title: String, _ detail: String, _ ok: Bool?, _ button: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if ok == true {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
            } else {
                Button(button, action: run)
            }
        }
        .padding(.vertical, 10)
    }
}

/// A plain titled window around a SwiftUI view; reused while open.
final class PrefsWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let title: String
    private let make: () -> NSView
    private let size: CGSize?
    var onClose: () -> Void = {}
    var onFocus: () -> Void = {}
    var isOpen: Bool { window?.isVisible == true }

    init(title: String, size: CGSize? = nil, make: @escaping () -> NSView) {
        self.title = title
        self.size = size
        self.make = make
    }

    func show() {
        if window == nil {
            let host = make()
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: size ?? host.fittingSize),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = title
            w.appearance = NSAppearance(named: .darkAqua) // matches the notch: dark, always
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = host
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowDidBecomeKey(_ notification: Notification) { onFocus() }

    func windowWillClose(_ notification: Notification) {
        onClose()
        DispatchQueue.main.async { [weak self] in self?.window = nil }
    }
}

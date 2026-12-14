import Foundation

/// Plain-text diagnostics in ~/Library/Logs/Cantica.log (kept under 1 MB), only when turned on.
enum Diag {
    private static let q = DispatchQueue(label: "cantica.diag")
    private static let url = ProcessInfo.processInfo.environment["CANTICA_LOG"].map { URL(fileURLWithPath: $0) } // tests
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Cantica.log")
    /// Off unless you turn on "Keep a troubleshooting log" (it names the songs you
    /// play), or while developer tools and tests run.
    static var isOn: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "troubleshootingLog") || d.bool(forKey: "developerTools")
            || ProcessInfo.processInfo.environment["CANTICA_LOG"] != nil
            || CommandLine.arguments.contains { ["--selftest", "--stress", "--probe"].contains($0) }
    }

    /// Deletes the log, e.g. when logging is turned off.
    static func erase() { q.async { try? FileManager.default.removeItem(at: url) } }

    static func log(_ text: String) {
        guard isOn else { return }
        let line = Data("\(Date()) \(text)\n".utf8)
        q.async {
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
                try? FileManager.default.removeItem(at: url)
            }
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
            else {
                try? line.write(to: url)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) // only you can read it
            }
        }
    }
}

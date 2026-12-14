import Foundation
import NaturalLanguage
import Translation

/// Line-by-line meaning of lyrics in another language (Hindi, Punjabi, Urdu,
/// Spanish, Korean…), translated on the Mac with Apple's Translation
/// (no network, no account). The language has to be downloaded once in
/// System Settings › General › Language & Region › Translation Languages.
enum Meaning {
    enum Result {
        case lines([String])
        case needsDownload(String)   // the language's name
        case unavailable(String)
    }

    private static let hinglish: Set<String> = ["hai", "hain", "mera", "meri", "tera", "teri", "dil", "main", "mein", "tum", "tu",
        "ki", "ka", "ke", "na", "nahi", "se", "ko", "jo", "yeh", "ye", "woh", "kya", "pyaar", "pyar", "ishq", "hum", "tujhe",
        "mujhe", "sajna", "yaara", "yaar", "kar", "karke", "raha", "rahi", "jaana", "aaja", "kyun", "bas", "abhi", "hoon"]

    /// The lyrics' language, or nil when they're already English.
    static func language(of lines: [String]) -> Locale.Language? {
        let text = lines.joined(separator: "\n")
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let lang = r.dominantLanguage else { return nil }
        if lang == .english {
            // Hindi/Punjabi typed in English letters reads as "English" to the recogniser.
            let words = text.lowercased().split { !$0.isLetter }
            let hits = words.filter { hinglish.contains(String($0)) }.count
            return words.count > 20 && Double(hits) / Double(words.count) > 0.12 ? Locale.Language(identifier: "hi") : nil
        }
        return Locale.Language(identifier: lang.rawValue)
    }

    static func translate(_ lines: [String], from source: Locale.Language) async -> Result {
        let target = Locale.Language(identifier: "en")
        let name = Locale.current.localizedString(forLanguageCode: source.languageCode?.identifier ?? "") ?? "this language"
        guard #available(macOS 26.0, *) else { return .unavailable("Needs macOS 26 or newer") }
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: break
        case .supported: return .needsDownload(name)
        default: return .unavailable("\(name) can't be translated on this Mac yet")
        }
        do {
            let session = TranslationSession(installedSource: source, target: target)
            let requests = lines.enumerated().map { TranslationSession.Request(sourceText: $0.element.isEmpty ? " " : $0.element, clientIdentifier: String($0.offset)) }
            let responses = try await session.translations(from: requests)
            var out = Array(repeating: "", count: lines.count)
            for r in responses { if let i = Int(r.clientIdentifier ?? ""), out.indices.contains(i) { out[i] = r.targetText } }
            return .lines(out)
        } catch {
            Diag.log("meaning: \(error)")
            return .unavailable("Couldn't translate these lyrics")
        }
    }
}

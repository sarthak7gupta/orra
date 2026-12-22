import Foundation

/// Languages offered for dictation: the ones OpenAI lists as well supported by Whisper.
public enum SpeechLanguage {
    public static let codes = [
        "af", "ar", "az", "be", "bg", "bs", "ca", "cs", "cy", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "gl",
        "he", "hi", "hr", "hu", "hy", "id", "is", "it", "ja", "kk", "kn", "ko", "lt", "lv", "mi", "mk", "mr", "ms", "ne",
        "nl", "no", "pl", "pt", "ro", "ru", "sk", "sl", "sr", "sv", "sw", "ta", "th", "tl", "tr", "uk", "ur", "vi", "zh"
    ]

    public static func name(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// Keeps real codes such as "es" or "pt-BR" and drops the rest. Empty means detect automatically.
    public static func valid(_ saved: [String]) -> [String] {
        var seen = Set<String>()
        return saved.compactMap { entry in
            let code = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = code.split(whereSeparator: { $0 == "-" || $0 == "_" })
            guard let language = parts.first?.lowercased(), codes.contains(language),
                  parts.allSatisfy({ $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }) else { return nil }
            let result = parts.count == 1 ? language : code
            return seen.insert(result).inserted ? result : nil
        }
    }

    /// "pt-BR" becomes "pt", the form speech models expect.
    static func base(_ code: String) -> String {
        code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? code
    }
}

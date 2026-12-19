import AppKit
import NaturalLanguage
import OrraCore

@MainActor
enum WordCompletion {
    static func finish(_ text: String, prefix: String, suffix: String, localBaseModel: Bool) -> String? {
        let checked = localBaseModel ? checkedWord(text, after: prefix) : text
        return AutocompleteEngine.fitSuggestion(checked, prefix: prefix, suffix: suffix)
    }

    /// Only inspect the current word in a bounded piece of local context. Never replace typed text.
    private static func checkedWord(_ suggestion: String, after prefix: String) -> String {
        guard let (_, part) = AutocompleteEngine.splitTrailingPartialWord(prefix),
              part.count >= 3, part.allSatisfy(\.isLetter) else { return suggestion }
        let addition = suggestion.prefix(while: \.isLetter)
        guard part.allSatisfy(\.isLowercase), part.unicodeScalars.allSatisfy({ $0.value < 0x0250 }),
              !suggestion.hasPrefix("'"), !suggestion.hasPrefix("’") else { return suggestion }
        let checker = NSSpellChecker.shared
        let sample = String(prefix.suffix(240))
        let locale = NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
        let language = locale.flatMap { id in
            checker.availableLanguages.first { $0 == id || $0.hasPrefix(id + "_") }
        } ?? checker.language()
        let word = part + addition
        guard checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                    inSpellDocumentWithTag: 0, wordCount: nil).location != NSNotFound else {
            return suggestion
        }
        let range = NSRange(location: sample.utf16.count - part.utf16.count, length: part.utf16.count)
        let choices = checker.completions(forPartialWordRange: range, in: sample, language: language,
                                          inSpellDocumentWithTag: 0) ?? []
        return AutocompleteEngine.repairWord(suggestion: suggestion, partial: part, completions: choices)
    }
}

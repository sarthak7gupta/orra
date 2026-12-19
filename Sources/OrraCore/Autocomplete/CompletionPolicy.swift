import Foundation

extension AutocompleteEngine {
    /// Do not guess the untyped portion of an address or edit inside an existing token.
    public static func canComplete(prefix: String, suffix: String) -> Bool {
        if let next = suffix.first, next.isLetter || next.isNumber { return false }
        let last = prefix.suffix(256).split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last ?? ""
        return !last.contains("@") && !last.contains("://") && !last.hasPrefix("www.")
    }

    /// A prediction that finishes after more typing may still be useful. Only consume
    /// text that was actually appended in the same field, including its exact whitespace.
    public static func remainingPrediction(
        _ text: String, prefix: String, currentPrefix: String, appended: String
    ) -> String? {
        let expected = prefix + appended
        guard !currentPrefix.isEmpty, currentPrefix.utf16.count >= prefix.utf16.count,
              expected.hasSuffix(currentPrefix),
              appended.isEmpty || text.lowercased().hasPrefix(appended.lowercased())
        else { return nil }
        let tail = String(text.dropFirst(appended.count))
        return tail.trimmingCharacters(in: .whitespaces).isEmpty ? nil : tail
    }

    /// Keep only content which can be inserted without overwriting existing text.
    public static func fitSuggestion(_ suggestion: String, prefix: String, suffix: String) -> String? {
        guard canComplete(prefix: prefix, suffix: suffix) else { return nil }
        // A prediction started a few letters ago can try to turn a product name
        // into a compound identifier. Evaluate this at the current caret.
        if suggestion.first?.isUppercase == true,
           let (_, word) = splitTrailingPartialWord(prefix), word.count >= 3, word.first?.isUppercase == true {
            return nil
        }
        let right = String(suffix.prefix(while: { !$0.isNewline })).trimmingCharacters(in: .whitespaces)
        var text = suggestion
        if !right.isEmpty {
            let first = right.prefix(while: { $0.isLetter || $0.isNumber })
            if !first.isEmpty {
                // A base model will often continue past the gap into the next words.
                // Don't consume even the first word the host already has.
                let parts = text.split(whereSeparator: \.isWhitespace)
                if let match = parts.first(where: { word in
                    word.prefix(while: { $0.isLetter || $0.isNumber }).lowercased() == first.lowercased()
                }) {
                    text = String(text[..<match.startIndex])
                } else if splitTrailingPartialWord(prefix) != nil && text.first?.isLetter == true {
                    text = String(text.prefix(while: \.isLetter))
                } else {
                    // We have no evidence that the continuation fits this gap.
                    return nil
                }
            } else if let mark = right.first, let index = text.firstIndex(of: mark) {
                text = String(text[..<index])
            }
            while let ch = text.last, ch.isWhitespace || ".,;:!?".contains(ch) { text.removeLast() }
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard let first = trimmed.first, trimmed.contains(where: { $0.isLetter || $0.isNumber || $0.isSymbol }),
              !(prefix.last?.isWhitespace == true && ".,:;?!)]}".contains(first)),
              !["draft:", "context:", "assistant:", "user:", "output:", "as an ai", "the passage continues with"].contains(where: lower.hasPrefix),
              !lower.contains("<|"), !lower.contains("://"), !lower.contains("@") else { return nil }
        let words = lower.split(whereSeparator: \.isWhitespace)
        if words.count >= 4 {
            for size in 2...min(5, words.count / 2) {
                if words.prefix(size).elementsEqual(words.dropFirst(size).prefix(size)) { return nil }
            }
        }
        return text
    }

    /// Retain a valid contextual prediction even when it isn't first in the spelling list.
    /// For an invalid join, offer only a repaired word, never the speculative sentence after it.
    public static func repairWord(
        suggestion: String, partial: String, completions: [String]
    ) -> String {
        let extensionText = suggestion.prefix(while: \.isLetter)
        let joined = partial + extensionText
        guard !completions.contains(joined) else { return suggestion }
        guard let candidate = completions.first(where: {
            $0.hasPrefix(partial) && $0.count > partial.count && $0.allSatisfy(\.isLetter)
        }) else { return suggestion }
        return String(candidate.dropFirst(partial.count))
    }
}

import Foundation

/// The base model continues plain text. Only the characters already typed at the
/// last word boundary are constrained. Punctuation and other scripts stay available.
struct BaseCompletion: Sendable {
    let prompt: String
    let replay: String
    let maxTokens: Int
    let maxWords: Int
    static let stop = ["\n", "\r", "<think>", "<|endoftext|>", "<|im_end|>"]

    var grammar: String {
        replay.isEmpty ? #"root ::= [^\r<]*"# : #"root ::= ""# + replay + #"" [^\r<]*"#
    }

    init(prefix: String, suffix: String, app: String?, title: String?, conversation: String? = nil, style: DictationStyle, budget: Int) {
        // Keep the most stable context at the front for prompt cache reuse.
        func label(_ text: String?) -> String {
            String((text ?? "").prefix(120)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let surface = label(app)
        let window = label(title)
        var header = surface.isEmpty ? "" : "Context: " + surface + (window.isEmpty ? "" : " (\(window))") + "\n"
        if let conversation, !conversation.isEmpty {
            header += "Recent conversation:\n" + conversation + "\n\n"
        }
        let following = String(suffix.prefix(200)).split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
        if !following.trimmingCharacters(in: .whitespaces).isEmpty {
            header += "The passage continues with “\(following)”\n"
        }
        switch style {
        case .chat: header += "A short message in a conversation.\n\n"
        case .email: header += "Email draft:\n"
        case .notes: header += "Notes:\n"
        default: header += "Draft:\n"
        }

        let text = String(prefix.suffix(AutocompleteEngine.localPrefixLimit))
        let split = AutocompleteEngine.splitTrailingPartialWord(text)
        var before = split?.context ?? text
        var anchor = split?.partialWord ?? ""
        if before.last == " " {
            before.removeLast()
            anchor = " " + anchor
        }
        replay = anchor
        // Keep chat control tokens from being interpreted by a local tokenizer.
        prompt = (header + before).replacingOccurrences(of: "<|", with: "< |")
        maxTokens = budget <= 24 ? 9 : budget <= 48 ? 15 : 36
        maxWords = budget <= 24 ? 4 : budget <= 48 ? 7 : 24
    }

    /// Stop only at a confirmed boundary. A period can also be part of a version or decimal.
    func finished(_ output: String) -> Bool {
        guard output.hasPrefix(replay) else { return false }
        let text = output.dropFirst(replay.count)
        return text.last == "?" || text.last == "!" ||
            text.contains(". ") || text.split(whereSeparator: \.isWhitespace).count > maxWords
    }

    func continuation(_ output: String, hitLimit: Bool) throws -> String {
        guard output.hasPrefix(replay) else { throw OrraError.decodingError("Incomplete word prefix.") }
        var text = String(output.dropFirst(replay.count))
        if let end = text.range(of: #"[.!?。！？](?=\s|$)"#, options: .regularExpression) {
            text = String(text[..<end.upperBound])
        } else if hitLimit, let last = text.last, last.isLetter || last.isNumber,
                  let boundary = text.lastIndex(where: \.isWhitespace), boundary != text.startIndex {
            // The last token can end halfway through a word.
            text = String(text[..<boundary])
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        var kept = words.prefix(maxWords)
        if hitLimit || words.count > maxWords {
            // Prefer an earlier complete clause over a dangling start of the next one.
            if let boundary = kept.firstIndex(where: { $0.hasSuffix(",") || $0.hasSuffix(";") }) {
                let clause = kept[...boundary].joined(separator: " ").dropLast()
                if !clause.isEmpty { return (text.first == " " ? " " : "") + clause }
            }
            let dangling: Set<String> = ["a", "an", "the", "to", "in", "at", "of", "on", "for", "or", "and", "with", "but", "that", "if", "because", "when", "as", "which"]
            while let last = kept.last, dangling.contains(last.lowercased()) { kept = kept.dropLast() }
        }
        guard !kept.isEmpty else { throw OrraError.decodingError("No usable continuation.") }
        return (text.first == " " ? " " : "") + kept.joined(separator: " ")
    }
}

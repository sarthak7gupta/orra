import Foundation

public struct AutocorrectSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var learnVocabulary: Bool
    public var learnTypingPatterns: Bool
    public var undoOnBackspace: Bool
    public var blockedBundleIDs: [String]

    public init(
        enabled: Bool = true,
        learnVocabulary: Bool = true,
        learnTypingPatterns: Bool = true,
        undoOnBackspace: Bool = true,
        blockedBundleIDs: [String] = []
    ) {
        self.enabled = enabled
        self.learnVocabulary = learnVocabulary
        self.learnTypingPatterns = learnTypingPatterns
        self.undoOnBackspace = undoOnBackspace
        self.blockedBundleIDs = blockedBundleIDs
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, learnVocabulary, learnTypingPatterns, undoOnBackspace, blockedBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let defaults = AutocorrectSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        self.learnVocabulary = try c.decodeIfPresent(Bool.self, forKey: .learnVocabulary) ?? defaults.learnVocabulary
        self.learnTypingPatterns = try c.decodeIfPresent(Bool.self, forKey: .learnTypingPatterns) ?? defaults.learnTypingPatterns
        self.undoOnBackspace = try c.decodeIfPresent(Bool.self, forKey: .undoOnBackspace) ?? defaults.undoOnBackspace
        self.blockedBundleIDs = try c.decodeIfPresent([String].self, forKey: .blockedBundleIDs) ?? defaults.blockedBundleIDs
    }
}

public struct LearnedWord: Codable, Equatable, Sendable {
    public var preferredCasing: String
    public var count: Int
    public var lastUsed: Date

    public init(preferredCasing: String, count: Int = 1, lastUsed: Date = Date()) {
        self.preferredCasing = preferredCasing
        self.count = count
        self.lastUsed = lastUsed
    }
}

public struct LearnedTypoPattern: Codable, Equatable, Sendable {
    public var correction: String
    public var count: Int
    public var lastUsed: Date

    public init(correction: String, count: Int = 1, lastUsed: Date = Date()) {
        self.correction = correction
        self.count = count
        self.lastUsed = lastUsed
    }
}

/// On-device learned typing profile: personal vocabulary, personal typo habits,
/// contextual word-pair bigrams, and user-reverted suppressions.
public struct PersonalTypingProfile: Codable, Equatable, Sendable {
    public var vocabulary: [String: LearnedWord]
    public var typoPatterns: [String: LearnedTypoPattern]
    public var bigrams: [String: Int]
    public var suppressions: [String: Int]
    public var totalCorrectionsApplied: Int
    public var totalUndos: Int

    public init(
        vocabulary: [String: LearnedWord] = [:],
        typoPatterns: [String: LearnedTypoPattern] = [:],
        bigrams: [String: Int] = [:],
        suppressions: [String: Int] = [:],
        totalCorrectionsApplied: Int = 0,
        totalUndos: Int = 0
    ) {
        self.vocabulary = vocabulary
        self.typoPatterns = typoPatterns
        self.bigrams = bigrams
        self.suppressions = suppressions
        self.totalCorrectionsApplied = totalCorrectionsApplied
        self.totalUndos = totalUndos
    }

    private enum CodingKeys: String, CodingKey {
        case vocabulary, typoPatterns, bigrams, suppressions, totalCorrectionsApplied, totalUndos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.vocabulary = try c.decodeIfPresent([String: LearnedWord].self, forKey: .vocabulary) ?? [:]
        self.typoPatterns = try c.decodeIfPresent([String: LearnedTypoPattern].self, forKey: .typoPatterns) ?? [:]
        self.bigrams = try c.decodeIfPresent([String: Int].self, forKey: .bigrams) ?? [:]
        self.suppressions = try c.decodeIfPresent([String: Int].self, forKey: .suppressions) ?? [:]
        self.totalCorrectionsApplied = try c.decodeIfPresent(Int.self, forKey: .totalCorrectionsApplied) ?? 0
        self.totalUndos = try c.decodeIfPresent(Int.self, forKey: .totalUndos) ?? 0
    }
}

/// Pure, deterministic, 100% on-device autocorrect engine with QWERTY-weighted
/// Damerau-Levenshtein matching, personal vocabulary learning, typo-pattern learning,
/// and bigram contextual ranking.
public enum AutocorrectEngine {
    public static let maxVocabularyEntries = 2_000
    public static let maxTypoPatternEntries = 500
    public static let maxBigramEntries = 2_000
    public static let minPersonalVocabProtectCount = 2
    public static let minPersonalPatternApplyCount = 2

    /// Uses the same fail-closed app blocklist as Tab Autocomplete (IDEs, terminals, password managers, Orra itself).
    public static func isAppAllowed(
        bundleID: String?,
        autocorrectSettings: AutocorrectSettings,
        userExcludedBundleIDs: [String]
    ) -> Bool {
        guard autocorrectSettings.enabled else { return false }
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        if AppContextResolver.isExcluded(bundleID: lower, userExcluded: userExcludedBundleIDs) {
            return false
        }
        if AutocompleteEngine.defaultDisabledBundleIDs.contains(lower) {
            return false
        }
        if AutocompleteEngine.defaultDisabledPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        let userBlocked = Set(autocorrectSettings.blockedBundleIDs.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        return !userBlocked.contains(lower)
    }

    /// Returns true if a token should NEVER be auto-corrected (URLs, emails, paths, code identifiers, numbers, acronyms).
    public static func shouldSkipWord(_ word: String, profile: PersonalTypingProfile? = nil) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // Allow short words ONLY if the user has an explicit learned typo pattern (e.g., "adn" -> "and").
        let lower = trimmed.lowercased()
        if trimmed.count < 3 {
            if let pattern = profile?.typoPatterns[lower], pattern.count >= minPersonalPatternApplyCount {
                return false
            }
            return true
        }
        if trimmed.count > 40 { return true }

        // Skip URLs, emails, file paths, mentions, hashtags, code tokens.
        if trimmed.contains("://") || trimmed.contains("@") || trimmed.contains("/")
            || trimmed.contains("\\") || trimmed.contains("_") || trimmed.contains(".") {
            return true
        }
        if trimmed.hasPrefix("#") || trimmed.hasPrefix("$") {
            return true
        }

        // Must be purely letters (with optional internal apostrophe or hyphen).
        var letterCount = 0
        var hasDigit = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.decimalDigits.contains(scalar) {
                hasDigit = true
                break
            }
            if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            } else if scalar != "'" && scalar != "\u{2019}" && scalar != "-" {
                return true
            }
        }
        if hasDigit || letterCount < 2 { return true }

        // Skip ALL-CAPS acronyms (API, DMG, HTTP) and mixed camelCase (SwiftUI, globalHotkey).
        let isAllUpper = trimmed == trimmed.uppercased() && trimmed != trimmed.lowercased()
        if isAllUpper { return true }

        let tail = trimmed.dropFirst()
        let hasInternalUpper = tail.contains { $0.isUppercase }
        if hasInternalUpper { return true }

        return false
    }

    /// Suggests a local correction for `word`, or `nil` if the word should be left untouched.
    /// - `isSystemSpelledCorrectly`: pass `true` when `NSSpellChecker` considers `word` valid.
    /// - `systemCandidates`: ordered guesses from `NSSpellChecker.guesses` (empty if `isSystemSpelledCorrectly == true`).
    public static func suggestCorrection(
        word: String,
        previousWord: String?,
        profile: PersonalTypingProfile,
        isSystemSpelledCorrectly: Bool,
        systemCandidates: [String],
        customDictionary: [DictionaryEntry] = []
    ) -> String? {
        guard !shouldSkipWord(word, profile: profile) else { return nil }
        let lower = word.lowercased()

        // 1. Respect user suppressions (reverted words are never auto-corrected again).
        if (profile.suppressions[lower] ?? 0) > 0 {
            return nil
        }

        // 2. Check explicit personal typo patterns FIRST (even for words like "teh" or user-specific habits).
        if let pattern = profile.typoPatterns[lower],
           pattern.count >= minPersonalPatternApplyCount,
           pattern.correction.lowercased() != lower {
            return preserveCase(of: word, onto: pattern.correction)
        }

        // 3. Protect learned personal vocabulary (names, Hinglish, domain terms typed >= 2 times).
        if let learned = profile.vocabulary[lower], learned.count >= minPersonalVocabProtectCount {
            return nil
        }

        // Protect exact custom dictionary replacements.
        let dictWords = customDictionary
            .map { $0.replacement.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains(" ") }
        if dictWords.contains(where: { $0.lowercased() == lower }) {
            return nil
        }

        // If the system dictionary already recognizes the word and no personal typo pattern matched, leave it alone.
        if isSystemSpelledCorrectly {
            return nil
        }

        // A missing apostrophe preserves every typed letter. Prefer the spellchecker's
        // first guess in that case over a nearby-key substitution (shes → shed).
        if let first = systemCandidates.first, first.count == lower.count + 1,
           first.lowercased().filter({ $0 != "'" && $0 != "’" }) == lower {
            return preserveCase(of: word, onto: first)
        }

        // 4. Build candidate pool: learned vocabulary + custom dictionary + system spellchecker guesses.
        struct ScoredCandidate {
            let text: String
            let score: Double // lower is better
        }

        let prevLower = previousWord?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let maxAllowedDistance: Double = word.count <= 4 ? 1.05 : 1.45

        var seen = Set<String>()
        var candidates: [ScoredCandidate] = []

        func evaluateCandidate(_ rawCandidate: String, sourceBonus: Double, freqCount: Int) {
            let trimmed = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains(" ") else { return }
            let candLower = trimmed.lowercased()
            guard candLower != lower, seen.insert(candLower).inserted else { return }
            guard abs(trimmed.count - word.count) <= 2 else { return }

            let dist = keyboardWeightedDistance(lower, candLower)
            guard dist <= maxAllowedDistance else { return }

            // Bigram context boost if user has typed `previousWord -> candidate` before.
            var bigramBonus = 0.0
            if let prevLower, !prevLower.isEmpty {
                let key = "\(prevLower)|\(candLower)"
                if let pairCount = profile.bigrams[key], pairCount > 0 {
                    bigramBonus = min(0.45, 0.15 * log2(Double(pairCount) + 1.0))
                }
            }

            let freqBonus = freqCount > 0 ? min(0.25, 0.08 * log2(Double(freqCount) + 1.0)) : 0.0
            let score = dist - sourceBonus - bigramBonus - freqBonus
            candidates.append(ScoredCandidate(text: trimmed, score: score))
        }

        // Personal vocabulary candidates (high trust when count >= 2)
        for (_, entry) in profile.vocabulary where entry.count >= minPersonalVocabProtectCount {
            evaluateCandidate(entry.preferredCasing, sourceBonus: 0.20, freqCount: entry.count)
        }

        // Custom Orra dictionary terms
        for term in dictWords {
            evaluateCandidate(term, sourceBonus: 0.22, freqCount: 2)
        }

        // System NSSpellChecker guesses (ordered by system confidence)
        for (idx, guess) in systemCandidates.prefix(6).enumerated() {
            let rankBonus = max(0.0, 0.12 - Double(idx) * 0.025)
            let learnedFreq = profile.vocabulary[guess.lowercased()]?.count ?? 0
            evaluateCandidate(guess, sourceBonus: rankBonus, freqCount: learnedFreq)
        }

        guard let best = candidates.min(by: { $0.score < $1.score }) else {
            return nil
        }

        // Require strong confidence so we never mangle unknown proper nouns.
        guard best.score <= 1.15 else { return nil }

        // If candidate comes from personal vocabulary with specific casing (e.g. "SwiftUI", "Orra"),
        // preserve that casing when the user typed lowercase.
        if let learned = profile.vocabulary[best.text.lowercased()],
           word == word.lowercased(),
           learned.preferredCasing != learned.preferredCasing.lowercased() {
            return learned.preferredCasing
        }

        return preserveCase(of: word, onto: best.text)
    }

    /// Records a committed word into personal vocabulary and contextual bigrams.
    public static func observeCommittedWord(
        _ word: String,
        previousWord: String?,
        settings: AutocorrectSettings,
        profile: inout PersonalTypingProfile,
        now: Date = Date()
    ) {
        guard !shouldSkipWord(word) else { return }
        let lower = word.lowercased()

        if settings.learnVocabulary {
            if var existing = profile.vocabulary[lower] {
                existing.count += 1
                existing.lastUsed = now
                // Keep capitalized casing if user consistently capitalizes it
                if word != lower {
                    existing.preferredCasing = word
                }
                profile.vocabulary[lower] = existing
            } else {
                profile.vocabulary[lower] = LearnedWord(preferredCasing: word, count: 1, lastUsed: now)
            }
            pruneVocabularyIfNeeded(&profile)
        }

        if settings.learnTypingPatterns,
           let prev = previousWord?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prev.isEmpty,
           !shouldSkipWord(prev) {
            let key = "\(prev.lowercased())|\(lower)"
            profile.bigrams[key, default: 0] += 1
            pruneBigramsIfNeeded(&profile)
        }
    }

    /// Learns a personal typo pattern when the user manually backspaces `deletedWord`
    /// and immediately retypes a similar `replacementWord` (weighted edit distance <= 1.6).
    public static func observeSelfCorrection(
        deletedWord: String,
        replacementWord: String,
        settings: AutocorrectSettings,
        profile: inout PersonalTypingProfile,
        now: Date = Date()
    ) {
        guard settings.learnTypingPatterns else { return }
        let oldTrimmed = deletedWord.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTrimmed = replacementWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard oldTrimmed.count >= 2, newTrimmed.count >= 2 else { return }

        let oldLower = oldTrimmed.lowercased()
        let newLower = newTrimmed.lowercased()
        guard oldLower != newLower else { return }
        guard abs(oldLower.count - newLower.count) <= 2 else { return }
        guard !shouldSkipWord(newTrimmed) else { return }

        let dist = keyboardWeightedDistance(oldLower, newLower)
        guard dist <= 1.6 else { return }

        if var existing = profile.typoPatterns[oldLower], existing.correction.lowercased() == newLower {
            existing.count += 1
            existing.lastUsed = now
            profile.typoPatterns[oldLower] = existing
        } else {
            profile.typoPatterns[oldLower] = LearnedTypoPattern(correction: newTrimmed, count: 1, lastUsed: now)
        }

        // If the deleted typo had previously accumulated a vocabulary count of 1, remove it so it doesn't protect itself.
        if let vocab = profile.vocabulary[oldLower], vocab.count <= 1 {
            profile.vocabulary.removeValue(forKey: oldLower)
        }

        pruneTypoPatternsIfNeeded(&profile)
    }

    /// Called when the user immediately hits Backspace to undo an auto-correction.
    /// Suppresses future corrections of `originalWord` and protects it in personal vocabulary.
    public static func observeUndo(
        originalWord: String,
        rejectedCorrection: String,
        profile: inout PersonalTypingProfile,
        now: Date = Date()
    ) {
        let lower = originalWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return }

        profile.totalUndos += 1
        profile.suppressions[lower, default: 0] += 1

        // Remove any learned typo pattern that triggered this unwanted correction.
        if let pattern = profile.typoPatterns[lower],
           pattern.correction.lowercased() == rejectedCorrection.lowercased() {
            profile.typoPatterns.removeValue(forKey: lower)
        }

        // Promote the user's intended word into protected personal vocabulary.
        let currentCount = profile.vocabulary[lower]?.count ?? 0
        profile.vocabulary[lower] = LearnedWord(
            preferredCasing: originalWord,
            count: max(currentCount + 1, minPersonalVocabProtectCount),
            lastUsed: now
        )
    }

    /// Preserves the capitalization style of `original` onto `replacement`.
    public static func preserveCase(of original: String, onto replacement: String) -> String {
        guard let firstOrig = original.first, !replacement.isEmpty else { return replacement }
        if original == original.uppercased() && original != original.lowercased() {
            return replacement.uppercased()
        }
        if firstOrig.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    // MARK: - QWERTY-Weighted Damerau-Levenshtein Distance

    /// Computes optimal string alignment (Damerau-Levenshtein) distance with reduced cost for:
    /// - adjacent-character transpositions (e.g. `teh` -> `the`): `0.70`
    /// - adjacent QWERTY key substitutions (e.g. `e` <-> `r`, `a` <-> `s`): `0.65`
    public static func keyboardWeightedDistance(_ a: String, _ b: String) -> Double {
        let s = Array(a.lowercased())
        let t = Array(b.lowercased())
        let m = s.count
        let n = t.count
        if m == 0 { return Double(n) }
        if n == 0 { return Double(m) }

        var dp = Array(repeating: Array(repeating: 0.0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = Double(i) }
        for j in 0...n { dp[0][j] = Double(j) }

        for i in 1...m {
            for j in 1...n {
                let subCost: Double
                if s[i - 1] == t[j - 1] {
                    subCost = 0.0
                } else if areQWERTYNeighbors(s[i - 1], t[j - 1]) {
                    subCost = 0.65
                } else {
                    subCost = 1.0
                }

                var best = min(
                    dp[i - 1][j] + 1.0,          // deletion
                    dp[i][j - 1] + 1.0,          // insertion
                    dp[i - 1][j - 1] + subCost   // substitution
                )

                if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + 0.70) // transposition
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    private static let qwertyCoords: [Character: (Double, Double)] = [
        "q": (0, 0), "w": (1, 0), "e": (2, 0), "r": (3, 0), "t": (4, 0),
        "y": (5, 0), "u": (6, 0), "i": (7, 0), "o": (8, 0), "p": (9, 0),
        "a": (0.25, 1), "s": (1.25, 1), "d": (2.25, 1), "f": (3.25, 1), "g": (4.25, 1),
        "h": (5.25, 1), "j": (6.25, 1), "k": (7.25, 1), "l": (8.25, 1),
        "z": (0.75, 2), "x": (1.75, 2), "c": (2.75, 2), "v": (3.75, 2), "b": (4.75, 2),
        "n": (5.75, 2), "m": (6.75, 2)
    ]

    private static func areQWERTYNeighbors(_ a: Character, _ b: Character) -> Bool {
        guard let p1 = qwertyCoords[a], let p2 = qwertyCoords[b] else { return false }
        let dx = p1.0 - p2.0
        let dy = p1.1 - p2.1
        return (dx * dx + dy * dy) <= 1.6
    }

    // MARK: - Bounded Profile Pruning

    private static func pruneVocabularyIfNeeded(_ profile: inout PersonalTypingProfile) {
        guard profile.vocabulary.count > maxVocabularyEntries else { return }
        let sorted = profile.vocabulary.sorted {
            if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
            return $0.value.lastUsed > $1.value.lastUsed
        }
        profile.vocabulary = Dictionary(uniqueKeysWithValues: sorted.prefix(maxVocabularyEntries).map { ($0.key, $0.value) })
    }

    private static func pruneTypoPatternsIfNeeded(_ profile: inout PersonalTypingProfile) {
        guard profile.typoPatterns.count > maxTypoPatternEntries else { return }
        let sorted = profile.typoPatterns.sorted {
            if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
            return $0.value.lastUsed > $1.value.lastUsed
        }
        profile.typoPatterns = Dictionary(uniqueKeysWithValues: sorted.prefix(maxTypoPatternEntries).map { ($0.key, $0.value) })
    }

    private static func pruneBigramsIfNeeded(_ profile: inout PersonalTypingProfile) {
        guard profile.bigrams.count > maxBigramEntries else { return }
        let sorted = profile.bigrams.sorted { $0.value > $1.value }
        profile.bigrams = Dictionary(uniqueKeysWithValues: sorted.prefix(maxBigramEntries).map { ($0.key, $0.value) })
    }
}

/// Atomic 0o600 local persistence for `PersonalTypingProfile`.
public final class AutocorrectProfileStore: @unchecked Sendable {
    private let fileURL: URL
    private let lock = NSLock()

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Orra", isDirectory: true)
        self.fileURL = base.appendingPathComponent("autocorrect-profile.json")
    }

    public func load() -> PersonalTypingProfile {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersonalTypingProfile.self, from: data) else {
            return PersonalTypingProfile()
        }
        return decoded
    }

    public func save(_ profile: PersonalTypingProfile) {
        lock.lock()
        defer { lock.unlock() }
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(profile) else { return }
        let tmp = dir.appendingPathComponent(".autocorrect-\(UUID().uuidString).tmp")
        if FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) {
            _ = try? FileManager.default.replaceItemAt(fileURL, withItemAt: tmp)
        }
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}

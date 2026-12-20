import Foundation
import OrraCore
import Testing

@Suite("AutocorrectEngine & PersonalTypingProfile")
struct AutocorrectTests {
    @Test("Missing apostrophe beats a frequent adjacent-key guess but respects undo")
    func missingApostrophe() {
        var profile = PersonalTypingProfile(vocabulary: ["shed": LearnedWord(preferredCasing: "shed", count: 4)])
        func correct(_ word: String, valid: Bool = false) -> String? {
            AutocorrectEngine.suggestCorrection(word: word, previousWord: nil, profile: profile,
                isSystemSpelledCorrectly: valid, systemCandidates: ["she's", "she", "shed"])
        }
        #expect(correct("shes") == "she's")
        #expect(correct("Shes") == "She's")
        #expect(correct("shed", valid: true) == nil)
        AutocorrectEngine.observeUndo(originalWord: "shes", rejectedCorrection: "she's", profile: &profile)
        #expect(correct("shes") == nil)
    }

    @Test("Skips URLs, emails, paths, code identifiers, numbers, acronyms, and short tokens")
    func skipRules() {
        #expect(AutocorrectEngine.shouldSkipWord("https://example.com"))
        #expect(AutocorrectEngine.shouldSkipWord("user@example.com"))
        #expect(AutocorrectEngine.shouldSkipWord("/usr/local/bin"))
        #expect(AutocorrectEngine.shouldSkipWord("snake_case"))
        #expect(AutocorrectEngine.shouldSkipWord("camelCase"))
        #expect(AutocorrectEngine.shouldSkipWord("SwiftUI"))
        #expect(AutocorrectEngine.shouldSkipWord("v1.0"))
        #expect(AutocorrectEngine.shouldSkipWord("HTTP"))
        #expect(AutocorrectEngine.shouldSkipWord("ok"))
        #expect(!AutocorrectEngine.shouldSkipWord("recieve"))
        #expect(!AutocorrectEngine.shouldSkipWord("Sarthak"))
    }

    @Test("QWERTY-weighted distance favors adjacent-key slips and transpositions over distant edits")
    func qwertyWeightedDistance() {
        // Adjacent transposition: "teh" -> "the" = 0.70
        let transposition = AutocorrectEngine.keyboardWeightedDistance("teh", "the")
        #expect(abs(transposition - 0.70) < 0.01)

        // Adjacent QWERTY key slip: 'r' is next to 'e' ("trest" vs "teest" -> "test" vs "trst")
        let neighborSlip = AutocorrectEngine.keyboardWeightedDistance("trst", "test")
        let farSlip = AutocorrectEngine.keyboardWeightedDistance("tmst", "test")
        #expect(neighborSlip < farSlip)
        #expect(abs(neighborSlip - 0.65) < 0.01)
        #expect(abs(farSlip - 1.0) < 0.01)
    }

    @Test("Learns personal vocabulary and protects custom names/jargon while correcting typos toward them")
    func personalVocabularyLearningAndProtection() {
        var profile = PersonalTypingProfile()
        let settings = AutocorrectSettings()

        // User types "Sarthak" twice -> becomes protected personal vocabulary
        AutocorrectEngine.observeCommittedWord("Sarthak", previousWord: "Hi", settings: settings, profile: &profile)
        AutocorrectEngine.observeCommittedWord("Sarthak", previousWord: "Thanks", settings: settings, profile: &profile)

        // Exact word is protected even if NSSpellChecker marks it misspelled
        let protected = AutocorrectEngine.suggestCorrection(
            word: "Sarthak",
            previousWord: "Hi",
            profile: profile,
            isSystemSpelledCorrectly: false,
            systemCandidates: ["Martha", "Earth"]
        )
        #expect(protected == nil)

        // A 1-edit transposition ("Sartahk") corrects to the user's learned name with casing preserved!
        let corrected = AutocorrectEngine.suggestCorrection(
            word: "Sartahk",
            previousWord: "Hi",
            profile: profile,
            isSystemSpelledCorrectly: false,
            systemCandidates: ["Martha"]
        )
        #expect(corrected == "Sarthak")
    }

    @Test("Learns recurring personal typo patterns from manual Backspace self-corrections")
    func personalTypoPatternLearning() {
        var profile = PersonalTypingProfile()
        let settings = AutocorrectSettings()

        // First self-correction: records pattern at count = 1 (not yet auto-applied)
        AutocorrectEngine.observeSelfCorrection(
            deletedWord: "teh",
            replacementWord: "the",
            settings: settings,
            profile: &profile
        )
        #expect(profile.typoPatterns["teh"]?.count == 1)
        #expect(AutocorrectEngine.suggestCorrection(
            word: "teh",
            previousWord: nil,
            profile: profile,
            isSystemSpelledCorrectly: true,
            systemCandidates: []
        ) == nil)

        // Second self-correction: promotes pattern to active (count = 2)
        AutocorrectEngine.observeSelfCorrection(
            deletedWord: "teh",
            replacementWord: "the",
            settings: settings,
            profile: &profile
        )
        #expect(profile.typoPatterns["teh"]?.count == 2)

        // Now "Teh" auto-corrects to "The" (preserving capitalization!)
        let suggestion = AutocorrectEngine.suggestCorrection(
            word: "Teh",
            previousWord: nil,
            profile: profile,
            isSystemSpelledCorrectly: false,
            systemCandidates: []
        )
        #expect(suggestion == "The")
    }

    @Test("Bigram context disambiguates competing spellchecker guesses")
    func bigramContextRanking() {
        var profile = PersonalTypingProfile()
        let settings = AutocorrectSettings()

        // User repeatedly types "design review"
        for _ in 0..<4 {
            AutocorrectEngine.observeCommittedWord("review", previousWord: "design", settings: settings, profile: &profile)
        }

        // Competing equal-distance candidates: "revive" vs "review" for "reveiw" after "design"
        let suggestion = AutocorrectEngine.suggestCorrection(
            word: "reveiw",
            previousWord: "design",
            profile: profile,
            isSystemSpelledCorrectly: false,
            systemCandidates: ["revive", "review"]
        )
        #expect(suggestion == "review")
    }

    @Test("Backspace undo suppresses future corrections and protects original word")
    func undoSuppressionAndProtection() {
        var profile = PersonalTypingProfile()
        profile.typoPatterns["orra"] = LearnedTypoPattern(correction: "aura", count: 3)

        // User hits Backspace to undo "orra" -> "aura"
        AutocorrectEngine.observeUndo(originalWord: "orra", rejectedCorrection: "aura", profile: &profile)

        #expect(profile.totalUndos == 1)
        #expect(profile.suppressions["orra"] == 1)
        #expect(profile.typoPatterns["orra"] == nil)
        #expect((profile.vocabulary["orra"]?.count ?? 0) >= AutocorrectEngine.minPersonalVocabProtectCount)

        // Never auto-corrected again
        let next = AutocorrectEngine.suggestCorrection(
            word: "orra",
            previousWord: nil,
            profile: profile,
            isSystemSpelledCorrectly: false,
            systemCandidates: ["aura", "oral"]
        )
        #expect(next == nil)
    }

    @Test("Profile store round-trips atomically and OrraSettings decodes autocorrect forward-compatibly")
    func persistenceAndForwardCompat() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("orra-ac-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = AutocorrectProfileStore(directory: tmpDir)
        var profile = PersonalTypingProfile()
        profile.vocabulary["orra"] = LearnedWord(preferredCasing: "Orra", count: 5)
        profile.typoPatterns["teh"] = LearnedTypoPattern(correction: "the", count: 3)
        profile.bigrams["design|review"] = 4
        profile.totalCorrectionsApplied = 7
        store.save(profile)

        let reloaded = store.load()
        #expect(reloaded.vocabulary["orra"]?.preferredCasing == "Orra")
        #expect(reloaded.typoPatterns["teh"]?.correction == "the")
        #expect(reloaded.bigrams["design|review"] == 4)
        #expect(reloaded.totalCorrectionsApplied == 7)

        // Forward-compatible decoding when autocorrect key is missing from older settings.json
        let oldJSON = Data("{}".utf8)
        let decoded = try JSONDecoder().decode(OrraSettings.self, from: oldJSON)
        #expect(decoded.autocorrect.enabled == true)
        #expect(decoded.autocorrect.learnVocabulary == true)
        #expect(decoded.autocorrect.learnTypingPatterns == true)
        #expect(decoded.autocorrect.undoOnBackspace == true)
    }
}

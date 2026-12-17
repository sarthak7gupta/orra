import AppKit
import Carbon.HIToolbox
import Foundation
import OrraCore

/// Coordinates 100% on-device local-learning auto-correct:
/// - Tracks the active typed word buffer and previous word for bigram context.
/// - On word boundaries (space/punctuation/Return), checks personal typo patterns,
///   learned vocabulary, custom dictionary, and macOS `NSSpellChecker`.
/// - Supports instant Backspace-undo of the last auto-correction (suppressing future unwanted edits).
/// - Detects manual Backspace self-corrections (`teh` -> Backspace -> `the`) to learn personal typing habits.
@MainActor
public final class AutocorrectCoordinator {
    private struct RecentCorrection {
        let originalWord: String
        let correctedWord: String
        let trailingDelimiter: String
        let targetPID: pid_t
        let appliedAt: TimeInterval
    }

    private let store: AutocorrectProfileStore
    public private(set) var profile: PersonalTypingProfile

    private var activeAppPID: pid_t?
    private var currentWord: String = ""
    private var previousWord: String?

    // Tracks a word the user is actively backspacing so we can learn manual self-corrections.
    private var deletedTail: [Character] = []
    private var pendingDeletedWord: String?
    private var lastAutoCorrection: RecentCorrection?

    private var saveTask: Task<Void, Never>?
    private var isDirty = false

    public var settingsProvider: (() -> OrraSettings)?
    public var isDictatingProvider: (() -> Bool)?
    public var onProfileUpdated: ((PersonalTypingProfile) -> Void)?

    public init(store: AutocorrectProfileStore = AutocorrectProfileStore()) {
        self.store = store
        self.profile = store.load()
    }

    /// Handles a keyDown event synchronously in the active CGEventTap path.
    /// Returns `true` ONLY when consuming Backspace to instantly undo a just-applied auto-correction.
    public func handleKeyDown(_ event: TypingKeyEvent) -> Bool {
        guard let settings = settingsProvider?(),
              settings.autocorrect.enabled,
              !(isDictatingProvider?() ?? false) else {
            resetBuffer()
            return false
        }

        // Ignore shortcuts / modifiers (Cmd, Ctrl, Option).
        if event.hasCommandOrControl || event.flags.contains(.maskAlternate) {
            resetBuffer()
            return false
        }

        let target = AccessibilityBridge.captureFrontmostTarget()
        guard AutocorrectEngine.isAppAllowed(
            bundleID: target.bundleID,
            autocorrectSettings: settings.autocorrect,
            userExcludedBundleIDs: settings.excludedBundleIDs
        ), let pid = target.pid else {
            resetBuffer()
            return false
        }

        if activeAppPID != pid {
            resetBuffer()
            activeAppPID = pid
        }

        let now = ProcessInfo.processInfo.systemUptime

        // 1. Handle Backspace: instant undo OR manual self-correction tracking.
        if event.keyCode == Int64(kVK_Delete) {
            if settings.autocorrect.undoOnBackspace,
               currentWord.isEmpty,
               let recent = lastAutoCorrection,
               recent.targetPID == pid,
               now - recent.appliedAt <= 4.0 {
                lastAutoCorrection = nil
                let deleteCount = recent.correctedWord.count + recent.trailingDelimiter.count
                let restoreText = recent.originalWord + recent.trailingDelimiter
                let preserve = settings.preserveClipboard

                AutocorrectEngine.observeUndo(
                    originalWord: recent.originalWord,
                    rejectedCorrection: recent.correctedWord,
                    profile: &profile
                )
                markDirtyAndScheduleSave()

                DispatchQueue.main.async {
                    _ = AccessibilityBridge.replacePrecedingCharacters(
                        deleteCount: deleteCount,
                        replacement: restoreText,
                        expectedTargetPID: pid,
                        preserveClipboard: preserve
                    )
                }
                return true
            }

            lastAutoCorrection = nil
            if let removed = currentWord.popLast() {
                deletedTail.append(removed)
                if currentWord.isEmpty, deletedTail.count >= 2 {
                    pendingDeletedWord = String(deletedTail.reversed())
                    deletedTail.removeAll()
                }
            } else {
                deletedTail.removeAll()
                pendingDeletedWord = nil
            }
            return false
        }

        // 2. Navigation / non-typing keys reset the buffer cleanly.
        let resetKeys: Set<Int64> = [
            Int64(kVK_Escape), Int64(kVK_Tab),
            Int64(kVK_UpArrow), Int64(kVK_DownArrow), Int64(kVK_LeftArrow), Int64(kVK_RightArrow),
            Int64(kVK_Home), Int64(kVK_End), Int64(kVK_PageUp), Int64(kVK_PageDown),
            Int64(kVK_ForwardDelete), Int64(kVK_Help)
        ]
        if resetKeys.contains(event.keyCode) {
            resetBuffer()
            return false
        }

        // 3. Word-boundary triggers: Space, Return, or punctuation.
        let isReturn = event.keyCode == Int64(kVK_Return) || event.keyCode == Int64(kVK_ANSI_KeypadEnter)
        let isSpace = event.keyCode == Int64(kVK_Space)
        let chars = event.characters

        if isReturn || isSpace || isBoundaryPunctuation(chars) {
            let typedWord = currentWord
            let prevWord = previousWord
            let deletedBefore = pendingDeletedWord
            currentWord = ""
            deletedTail.removeAll()
            pendingDeletedWord = nil

            guard !typedWord.isEmpty else {
                if isReturn { previousWord = nil }
                return false
            }

            let delimiter = isReturn ? "" : (isSpace ? " " : chars)
            let preserve = settings.preserveClipboard

            // Evaluate local auto-correct asynchronously right after the delimiter key lands.
            let autoSettings = settings.autocorrect
            let customDict = settings.dictionary
            let expectedPID = pid

            DispatchQueue.main.async { [weak self] in
                self?.processCommittedWord(
                    typedWord: typedWord,
                    previousWord: prevWord,
                    deletedBefore: deletedBefore,
                    delimiter: delimiter,
                    isReturn: isReturn,
                    targetPID: expectedPID,
                    settings: autoSettings,
                    customDictionary: customDict,
                    preserveClipboard: preserve
                )
            }
            return false
        }

        // 4. Regular character typed into current word buffer.
        if !chars.isEmpty {
            lastAutoCorrection = nil
            // If user backspaced part of a word and started typing again, capture the full original word for learning.
            if !deletedTail.isEmpty {
                let reconstructed = currentWord + String(deletedTail.reversed())
                if reconstructed.count >= 2 {
                    pendingDeletedWord = reconstructed
                }
                deletedTail.removeAll()
            }
            currentWord.append(chars)
            if currentWord.count > 48 {
                currentWord = ""
            }
        }
        return false
    }

    public func resetBuffer() {
        currentWord = ""
        previousWord = nil
        deletedTail.removeAll()
        pendingDeletedWord = nil
        lastAutoCorrection = nil
    }

    public func resetProfile() {
        resetBuffer()
        profile = PersonalTypingProfile()
        store.reset()
        isDirty = false
        onProfileUpdated?(profile)
    }

    public func removeLearnedPattern(_ typo: String) {
        profile.typoPatterns.removeValue(forKey: typo.lowercased())
        markDirtyAndScheduleSave()
    }

    public func removeLearnedWord(_ word: String) {
        profile.vocabulary.removeValue(forKey: word.lowercased())
        markDirtyAndScheduleSave()
    }

    public func flushIfNeeded() {
        saveTask?.cancel()
        saveTask = nil
        if isDirty {
            isDirty = false
            store.save(profile)
        }
    }

    // MARK: - Private

    private func processCommittedWord(
        typedWord: String,
        previousWord: String?,
        deletedBefore: String?,
        delimiter: String,
        isReturn: Bool,
        targetPID: pid_t,
        settings: AutocorrectSettings,
        customDictionary: [DictionaryEntry],
        preserveClipboard: Bool
    ) {
        // Check macOS local spellchecker (fast, on-device, zero network).
        let checker = NSSpellChecker.shared
        let nsWord = typedWord as NSString
        let misspelledRange = checker.checkSpelling(of: typedWord, startingAt: 0)
        let isSystemCorrect = misspelledRange.location == NSNotFound

        let systemGuesses: [String]
        if isSystemCorrect {
            systemGuesses = []
        } else {
            let range = NSRange(location: 0, length: nsWord.length)
            systemGuesses = checker.guesses(forWordRange: range, in: typedWord, language: nil, inSpellDocumentWithTag: 0) ?? []
        }

        if let correction = AutocorrectEngine.suggestCorrection(
            word: typedWord,
            previousWord: previousWord,
            profile: profile,
            isSystemSpelledCorrectly: isSystemCorrect,
            systemCandidates: systemGuesses,
            customDictionary: customDictionary
        ), !isReturn {
            // Replace `typedWord + delimiter` with `correction + delimiter` safely.
            let deleteCount = typedWord.count + delimiter.count
            let replacement = correction + delimiter
            let applied = AccessibilityBridge.replacePrecedingCharacters(
                deleteCount: deleteCount,
                replacement: replacement,
                expectedTargetPID: targetPID,
                preserveClipboard: preserveClipboard
            )
            if applied {
                profile.totalCorrectionsApplied += 1
                lastAutoCorrection = RecentCorrection(
                    originalWord: typedWord,
                    correctedWord: correction,
                    trailingDelimiter: delimiter,
                    targetPID: targetPID,
                    appliedAt: ProcessInfo.processInfo.systemUptime
                )
                AutocorrectEngine.observeCommittedWord(
                    correction,
                    previousWord: previousWord,
                    settings: settings,
                    profile: &profile
                )
                self.previousWord = correction
                markDirtyAndScheduleSave()
                return
            }
        }

        // No auto-correction applied: learn vocabulary, bigrams, and any manual self-correction!
        if let deletedBefore {
            AutocorrectEngine.observeSelfCorrection(
                deletedWord: deletedBefore,
                replacementWord: typedWord,
                settings: settings,
                profile: &profile
            )
        }
        AutocorrectEngine.observeCommittedWord(
            typedWord,
            previousWord: previousWord,
            settings: settings,
            profile: &profile
        )
        self.previousWord = isReturn ? nil : typedWord
        markDirtyAndScheduleSave()
    }

    private func isBoundaryPunctuation(_ chars: String) -> Bool {
        guard chars.count == 1, let ch = chars.first else { return false }
        return ch == "." || ch == "," || ch == "!" || ch == "?" || ch == ";" || ch == ":"
    }

    private func markDirtyAndScheduleSave() {
        isDirty = true
        onProfileUpdated?(profile)
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            self.flushIfNeeded()
        }
    }
}

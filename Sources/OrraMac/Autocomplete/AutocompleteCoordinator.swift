import AppKit
import Carbon.HIToolbox
import Foundation
import OrraCore

public struct TypingKeyEvent: Sendable {
    public let keyCode: Int64
    public let flags: CGEventFlags
    public let characters: String

    public init(keyCode: Int64, flags: CGEventFlags, characters: String = "") {
        self.keyCode = keyCode
        self.flags = flags
        self.characters = characters
    }

    public var hasCommandOrControl: Bool {
        flags.contains(.maskCommand) || flags.contains(.maskControl)
    }

    public func matchesAcceptKey(_ acceptKey: AutocompleteAcceptKey) -> Bool {
        let disallowed: CGEventFlags = [.maskCommand, .maskControl, .maskShift]
        switch acceptKey {
        case .tab:
            return keyCode == Int64(kVK_Tab)
                && !flags.contains(.maskAlternate)
                && flags.intersection(disallowed).isEmpty
        case .rightArrow:
            return keyCode == Int64(kVK_RightArrow)
                && !flags.contains(.maskAlternate)
                && flags.intersection(disallowed).isEmpty
        case .optionTab:
            return keyCode == Int64(kVK_Tab)
                && flags.contains(.maskAlternate)
                && flags.intersection(disallowed).isEmpty
        }
    }
}

/// Coordinates debounced, PID- and caret-verified context-aware Tab autocomplete.
/// - Offloads AX cursor-context reads off `@MainActor` so typing is never stalled.
/// - Cancels immediately on next keystroke, navigation/shortcut key, mouse click, scroll, app switch, dictation, sleep, or lock.
/// - Hard-skips IDEs, terminals, password managers, and `AXSecureTextField`.
@MainActor
public final class AutocompleteCoordinator {
    private struct ActiveSuggestion {
        var text: String
        let targetPID: pid_t
        let targetBundleID: String?
        let elementBox: AXElementBox
        var caretLocation: Int
        var caretRectAX: CGRect?
        let fieldRectAX: CGRect?
    }

    private let overlay = GhostSuggestionController()
    private let keychain: KeychainStore

    private var activeSuggestion: ActiveSuggestion?
    private var typedBuffer: String = ""
    private var typedBufferPID: pid_t?
    private var debounceTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    public var settingsProvider: (() -> OrraSettings)?
    public var isDictatingProvider: (() -> Bool)?
    public var onSuggestionAccepted: ((String) -> Void)?

    public init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    public var hasActiveSuggestion: Bool {
        activeSuggestion != nil
    }

    /// Handles a global keyDown event synchronously in the active CGEventTap decision path.
    /// Returns `true` ONLY when consuming the accept key or Escape to dismiss a visible suggestion.
    public func handleKeyDown(_ event: TypingKeyEvent) -> Bool {
        guard let settings = settingsProvider?(),
              settings.autocomplete.enabled,
              !(isDictatingProvider?() ?? false) else {
            if activeSuggestion != nil { dismiss() }
            return false
        }

        // If a suggestion is currently visible, handle Accept, Escape, or Cotabby-style live prefix consumption.
        if var suggestion = activeSuggestion {
            if event.matchesAcceptKey(settings.autocomplete.acceptKey) {
                let (chunk, remaining) = AutocompleteEngine.splitNextWordChunk(suggestion.text)
                guard !chunk.isEmpty else {
                    dismiss(clearBuffer: false)
                    return true
                }
                let expectedCaret = suggestion.caretLocation
                typedBuffer.append(chunk)
                if typedBuffer.count > 500 { typedBuffer = String(typedBuffer.suffix(500)) }
                onSuggestionAccepted?(chunk)

                let preserve = settings.preserveClipboard
                let targetPID = suggestion.targetPID
                let targetBundleID = suggestion.targetBundleID
                let elementBox = suggestion.elementBox
                DispatchQueue.main.async {
                    _ = AccessibilityBridge.insertAutocomplete(
                        chunk,
                        expectedTargetPID: targetPID,
                        expectedBundleID: targetBundleID,
                        expectedElement: elementBox,
                        expectedCaretLocation: expectedCaret,
                        preserveClipboard: preserve
                    )
                }

                if remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dismiss(clearBuffer: false)
                    scheduleDebouncedCompletion(settings: settings)
                } else {
                    suggestion.text = remaining
                    if suggestion.caretLocation >= 0 {
                        suggestion.caretLocation += chunk.utf16.count
                    }
                    if var rect = suggestion.caretRectAX {
                        let fontSize: CGFloat = (rect.height >= 12 && rect.height <= 32)
                            ? min(18, max(13, round(rect.height * 0.74 * 2) / 2))
                            : 14.5
                        let advance = (chunk as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize)]).width
                        rect.origin.x += advance
                        suggestion.caretRectAX = rect
                    }
                    activeSuggestion = suggestion
                    overlay.show(
                        suggestion: suggestion.text,
                        acceptKey: settings.autocomplete.acceptKey,
                        caretRectAX: suggestion.caretRectAX,
                        fieldRectAX: suggestion.fieldRectAX
                    )
                }
                return true
            }
            if event.keyCode == Int64(kVK_Escape) {
                dismiss(clearBuffer: false)
                return true
            }
            // If user types the exact next character(s) of the ghost suggestion, consume them smoothly in-place!
            if !event.hasCommandOrControl,
               !event.flags.contains(.maskAlternate),
               !event.characters.isEmpty,
               suggestion.text.lowercased().hasPrefix(event.characters.lowercased()) {
                typedBuffer.append(event.characters)
                if typedBuffer.count > 500 { typedBuffer = String(typedBuffer.suffix(500)) }
                suggestion.text = String(suggestion.text.dropFirst(event.characters.count))
                if suggestion.caretLocation >= 0 {
                    suggestion.caretLocation += event.characters.utf16.count
                }
                if suggestion.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dismiss(clearBuffer: false)
                    scheduleDebouncedCompletion(settings: settings)
                } else {
                    activeSuggestion = suggestion
                    overlay.show(
                        suggestion: suggestion.text,
                        acceptKey: settings.autocomplete.acceptKey,
                        caretRectAX: suggestion.caretRectAX,
                        fieldRectAX: suggestion.fieldRectAX
                    )
                }
                return false
            }
            // Any other keystroke dismisses the stale suggestion and lets the key pass through.
            dismiss(clearBuffer: false)
        }

        // Navigation, function keys, Return, and shortcuts ALWAYS cancel pending debounce/requests.
        let nonTypingKeys: Set<Int64> = [
            Int64(kVK_Escape), Int64(kVK_Tab), Int64(kVK_Return), Int64(kVK_ANSI_KeypadEnter),
            Int64(kVK_UpArrow), Int64(kVK_DownArrow), Int64(kVK_LeftArrow), Int64(kVK_RightArrow),
            Int64(kVK_Home), Int64(kVK_End), Int64(kVK_PageUp), Int64(kVK_PageDown),
            Int64(kVK_ForwardDelete), Int64(kVK_Help),
            Int64(kVK_F1), Int64(kVK_F2), Int64(kVK_F3), Int64(kVK_F4),
            Int64(kVK_F5), Int64(kVK_F6), Int64(kVK_F7), Int64(kVK_F8),
            Int64(kVK_F9), Int64(kVK_F10), Int64(kVK_F11), Int64(kVK_F12)
        ]
        if event.hasCommandOrControl || nonTypingKeys.contains(event.keyCode) {
            dismiss(clearBuffer: true)
            return false
        }

        // Maintain fallback typed buffer for Electron/web apps where AXSelectedTextRange is unavailable.
        let currentPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if typedBufferPID != currentPID {
            typedBuffer = ""
            typedBufferPID = currentPID
        }
        if event.keyCode == Int64(kVK_Delete) {
            if !typedBuffer.isEmpty { typedBuffer.removeLast() }
        } else if !event.characters.isEmpty {
            typedBuffer.append(event.characters)
            if typedBuffer.count > 500 {
                typedBuffer = String(typedBuffer.suffix(500))
            }
        }

        scheduleDebouncedCompletion(settings: settings)
        return false
    }

    public func dismissIfActive() {
        typedBuffer = ""
        guard activeSuggestion != nil || debounceTask != nil || requestTask != nil else { return }
        dismiss(clearBuffer: true)
    }

    public func dismiss(clearBuffer: Bool = true) {
        generation &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        requestTask?.cancel()
        requestTask = nil
        activeSuggestion = nil
        if clearBuffer {
            typedBuffer = ""
        }
        overlay.hide()
    }

    private func scheduleDebouncedCompletion(settings: OrraSettings) {
        generation &+= 1
        let activeGen = generation
        debounceTask?.cancel()
        requestTask?.cancel()

        let delayMs = settings.autocomplete.debounceMilliseconds

        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard let self, !Task.isCancelled, self.generation == activeGen else { return }
            guard !(self.isDictatingProvider?() ?? false) else { return }
            self.triggerCompletion(generation: activeGen)
        }
    }

    private func triggerCompletion(generation activeGen: UInt64) {
        guard let settings = settingsProvider?(), settings.autocomplete.enabled else { return }
        let target = AccessibilityBridge.captureFrontmostTarget()

        guard AutocompleteEngine.isAppAllowed(
            bundleID: target.bundleID,
            autocompleteSettings: settings.autocomplete,
            userExcludedBundleIDs: settings.excludedBundleIDs
        ), let pid = target.pid else {
            return
        }

        let autoSettings = settings.autocomplete
        let excludedBundles = settings.excludedBundleIDs
        let effectiveStyle = AppContextResolver.resolveStyle(
            defaultStyle: settings.style,
            appAwareEnabled: settings.appAwareStylesEnabled,
            customRules: settings.appStyleRules,
            bundleID: target.bundleID,
            appName: target.appName
        )
        let keychain = self.keychain
        let fallbackPrefix = self.typedBufferPID == pid ? self.typedBuffer : nil

        requestTask?.cancel()
        requestTask = Task { @MainActor [weak self] in
            // Offload AX cursor reads & Keychain lookup off @MainActor so the CGEventTap never stalls.
            let fetched: (TextFieldCursorContext, LLMProvider)? = await Task.detached(priority: .userInitiated) {
                guard let cursorCtx = AccessibilityBridge.readCursorContext(
                    expectedPID: pid,
                    fallbackPrefix: fallbackPrefix
                ) else {
                    return nil
                }
                guard AutocompleteEngine.shouldTrigger(
                    bundleID: target.bundleID,
                    prefix: cursorCtx.prefix,
                    autocompleteSettings: autoSettings,
                    userExcludedBundleIDs: excludedBundles
                ) else {
                    return nil
                }
                guard let llm = try? AutocompleteEngine.makeProvider(settings: autoSettings, secrets: keychain) else {
                    return nil
                }
                return (cursorCtx, llm)
            }.value

            guard let self, !Task.isCancelled, self.generation == activeGen else { return }
            guard let (cursorCtx, llm) = fetched else { return }

            // Determine if the user is mid-word (trailing token isn't a valid complete word) so
            // base-model GBNF forces finishing that word before inserting a space.
            let forceCompleteWord: Bool
            if let (_, partial) = AutocompleteEngine.splitTrailingPartialWord(cursorCtx.prefix) {
                let misspelled = NSSpellChecker.shared.checkSpelling(of: partial, startingAt: 0)
                forceCompleteWord = misspelled.location != NSNotFound
            } else {
                forceCompleteWord = false
            }

            let prompt = AutocompleteEngine.buildPrompt(
                prefix: cursorCtx.prefix,
                suffix: cursorCtx.suffix,
                appName: target.appName,
                windowTitle: cursorCtx.windowTitle,
                style: effectiveStyle,
                predictionLength: autoSettings.predictionLength,
                forceCompleteTrailingWord: forceCompleteWord
            )

            do {
                let raw = try await llm.complete(prompt: prompt)
                guard !Task.isCancelled, self.generation == activeGen else { return }
                guard !(self.isDictatingProvider?() ?? false) else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }

                guard let cleaned = AutocompleteEngine.sanitizeSuggestion(
                    raw,
                    prefix: cursorCtx.prefix,
                    predictionLength: autoSettings.predictionLength
                ) else {
                    return
                }

                self.activeSuggestion = ActiveSuggestion(
                    text: cleaned,
                    targetPID: pid,
                    targetBundleID: target.bundleID,
                    elementBox: cursorCtx.elementBox,
                    caretLocation: cursorCtx.caretLocation,
                    caretRectAX: cursorCtx.caretRectAX,
                    fieldRectAX: cursorCtx.fieldRectAX
                )
                self.overlay.show(
                    suggestion: cleaned,
                    acceptKey: autoSettings.acceptKey,
                    caretRectAX: cursorCtx.caretRectAX,
                    fieldRectAX: cursorCtx.fieldRectAX
                )
            } catch {
                // Autocomplete is opportunistic; never disturb the user with error popups while typing.
            }
        }
    }
}

import AppKit
import Carbon.HIToolbox
import Foundation
import OrraCore

public struct TypingKeyEvent: Sendable {
    public let keyCode: Int64
    public let flags: CGEventFlags

    public init(keyCode: Int64, flags: CGEventFlags) {
        self.keyCode = keyCode
        self.flags = flags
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

/// Coordinates debounced, PID-verified context-aware Tab autocomplete.
/// - Cancels immediately on next keystroke, app switch, dictation start, sleep, or lock.
/// - Hard-skips IDEs, terminals, password managers, and `AXSecureTextField`.
@MainActor
public final class AutocompleteCoordinator {
    private struct ActiveSuggestion {
        let text: String
        let targetPID: pid_t
        let targetBundleID: String?
    }

    private let overlay = GhostSuggestionController()
    private let keychain: KeychainStore

    private var activeSuggestion: ActiveSuggestion?
    private var debounceTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    public var settingsProvider: (() -> OrraSettings)?
    public var isDictatingProvider: (() -> Bool)?

    public init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    public var hasActiveSuggestion: Bool {
        activeSuggestion != nil
    }

    /// Handles a global keyDown event synchronously in the CGEventTap decision path.
    /// Returns `true` ONLY when consuming the accept key or Escape to dismiss a visible suggestion.
    public func handleKeyDown(_ event: TypingKeyEvent) -> Bool {
        guard let settings = settingsProvider?(),
              settings.autocomplete.enabled,
              !(isDictatingProvider?() ?? false) else {
            if activeSuggestion != nil { dismiss() }
            return false
        }

        // If a suggestion is currently visible, handle Accept or Escape synchronously.
        if let suggestion = activeSuggestion {
            if event.matchesAcceptKey(settings.autocomplete.acceptKey) {
                dismiss()
                let preserve = settings.preserveClipboard
                DispatchQueue.main.async {
                    _ = AccessibilityBridge.insertText(
                        suggestion.text,
                        pressEnter: false,
                        preserveClipboard: preserve,
                        expectedTargetPID: suggestion.targetPID,
                        expectedBundleID: suggestion.targetBundleID
                    )
                }
                return true
            }
            if event.keyCode == Int64(kVK_Escape) {
                dismiss()
                return true
            }
            // Any other keystroke dismisses the stale suggestion and lets the key pass through.
            dismiss()
        }

        // Ignore shortcuts (Cmd+C, Ctrl+R, etc.) and navigation/function keys.
        guard !event.hasCommandOrControl else { return false }
        let nonTypingKeys: Set<Int64> = [
            Int64(kVK_Escape), Int64(kVK_Tab), Int64(kVK_Return), Int64(kVK_ANSI_KeypadEnter),
            Int64(kVK_UpArrow), Int64(kVK_DownArrow), Int64(kVK_LeftArrow), Int64(kVK_RightArrow),
            Int64(kVK_Home), Int64(kVK_End), Int64(kVK_PageUp), Int64(kVK_PageDown)
        ]
        guard !nonTypingKeys.contains(event.keyCode) else { return false }

        scheduleDebouncedCompletion(settings: settings)
        return false
    }

    public func dismiss() {
        generation &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        requestTask?.cancel()
        requestTask = nil
        activeSuggestion = nil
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
        ) else {
            return
        }

        guard let pid = target.pid,
              let cursorCtx = AccessibilityBridge.readCursorContext(expectedPID: pid) else {
            return
        }

        guard AutocompleteEngine.shouldTrigger(
            bundleID: target.bundleID,
            prefix: cursorCtx.prefix,
            autocompleteSettings: settings.autocomplete,
            userExcludedBundleIDs: settings.excludedBundleIDs
        ) else {
            return
        }

        let effectiveStyle = AppContextResolver.resolveStyle(
            defaultStyle: settings.style,
            appAwareEnabled: settings.appAwareStylesEnabled,
            customRules: settings.appStyleRules,
            bundleID: target.bundleID,
            appName: target.appName
        )

        let prompt = AutocompleteEngine.buildPrompt(
            prefix: cursorCtx.prefix,
            suffix: cursorCtx.suffix,
            appName: target.appName,
            style: effectiveStyle
        )

        let autoSettings = settings.autocomplete
        let keychain = self.keychain

        requestTask?.cancel()
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let llm = try AutocompleteEngine.makeProvider(settings: autoSettings, secrets: keychain) else {
                    return
                }
                let raw = try await llm.complete(prompt: prompt)
                guard !Task.isCancelled, self.generation == activeGen else { return }
                guard !(self.isDictatingProvider?() ?? false) else { return }

                // Verify user is still in the exact same application before showing ghost text.
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }

                guard let cleaned = AutocompleteEngine.sanitizeSuggestion(raw, prefix: cursorCtx.prefix) else {
                    return
                }

                self.activeSuggestion = ActiveSuggestion(
                    text: cleaned,
                    targetPID: pid,
                    targetBundleID: target.bundleID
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

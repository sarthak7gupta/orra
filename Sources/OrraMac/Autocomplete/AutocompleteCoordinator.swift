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
/// - Reconciles local predictions with subsequent typing. Navigation and focus changes invalidate all work.
/// - Hard-skips IDEs, terminals, password managers, and `AXSecureTextField`.
@MainActor
public final class AutocompleteCoordinator {
    private struct ActiveSuggestion {
        var text: String
        let targetPID: pid_t
        let elementBox: AXElementBox
        var caretLocation: Int
        var caretRectAX: CGRect?
        let fieldRectAX: CGRect?
        let hasFollowingText: Bool
    }

    private let visualContext = VisualContext()
    private let overlay = GhostSuggestionController()
    private let keychain: KeychainStore

    private var activeSuggestion: ActiveSuggestion?
    private var typedBuffer: String = ""
    private var typedBufferPID: pid_t?
    private var debounceTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var appended = ""
    private var alignmentTask: Task<Void, Never>?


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
            dismissIfActive()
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

                let targetPID = suggestion.targetPID
                let elementBox = suggestion.elementBox
                DispatchQueue.main.async { [weak self] in
                    guard AccessibilityBridge.insertAutocomplete(
                        chunk,
                        expectedTargetPID: targetPID,
                        expectedElement: elementBox,
                        expectedCaretLocation: expectedCaret
                    ) else {
                        self?.dismiss()
                        return
                    }
                    self?.onSuggestionAccepted?(chunk)
                }

                if remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    dismiss(clearBuffer: false)
                    scheduleDebouncedCompletion(settings: settings)
                } else {
                    suggestion.text = remaining
                    if suggestion.caretLocation >= 0 {
                        suggestion.caretLocation += chunk.utf16.count
                    }
                    advance(suggestion, by: chunk, key: settings.autocomplete.acceptKey)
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
                    advance(suggestion, by: event.characters, key: settings.autocomplete.acceptKey)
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

        if settings.autocomplete.predictsAhead, requestTask != nil,
           event.keyCode != Int64(kVK_Delete), !event.characters.isEmpty, appended.count < 32 {
            appended += event.characters
        } else {
            scheduleDebouncedCompletion(settings: settings)
        }
        return false
    }

    public func dismissIfActive() {
        typedBuffer = ""
        guard activeSuggestion != nil || debounceTask != nil || requestTask != nil else { visualContext.clear(); return }
        dismiss(clearBuffer: true)
    }

    public func dismiss(clearBuffer: Bool = true) {
        generation &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        requestTask?.cancel()
        requestTask = nil
        alignmentTask?.cancel()
        alignmentTask = nil
        appended = ""
        activeSuggestion = nil
        if clearBuffer {
            visualContext.clear()
            typedBuffer = ""
        }
        overlay.hide()
    }

    private func display(_ suggestion: ActiveSuggestion, key: AutocompleteAcceptKey) {
        activeSuggestion = suggestion
        overlay.show(
            suggestion: suggestion.text, acceptKey: key, caretRectAX: suggestion.caretRectAX,
            fieldRectAX: suggestion.fieldRectAX, hasFollowingText: suggestion.hasFollowingText
        )
    }

    private func advance(_ next: ActiveSuggestion, by text: String, key: AutocompleteAcceptKey) {
        var moved = next
        if var rect = moved.caretRectAX {
            let size = GhostSuggestionController.fontSize(at: rect)
            rect.origin.x += (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width
            moved.caretRectAX = rect
        }
        display(moved, key: key)
        alignmentTask?.cancel()
        alignmentTask = Task { [weak self] in
            // The host updates its accessibility tree after processing the keystrokes.
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let self else { return }
            let cursor = await self.readCursor(pid: next.targetPID, limit: 80)
            guard !Task.isCancelled, var current = self.activeSuggestion else { return }
            guard let cursor, next.elementBox.matches(cursor.elementBox.element),
                  cursor.caretLocation == next.caretLocation,
                  AutocompleteEngine.fitSuggestion(current.text, prefix: cursor.prefix, suffix: cursor.suffix) == current.text else {
                self.dismiss()
                return
            }
            current.caretRectAX = cursor.caretRectAX ?? current.caretRectAX
            self.display(current, key: key)
        }
    }

    private func readCursor(pid: pid_t, limit: Int) async -> TextFieldCursorContext? {
        let fallback = typedBufferPID == pid ? typedBuffer : nil
        return await Task.detached(priority: .userInitiated) {
            AccessibilityBridge.readCursorContext(expectedPID: pid, maxPrefix: limit, fallbackPrefix: fallback)
        }.value
    }

    private func scheduleDebouncedCompletion(settings: OrraSettings) {
        generation &+= 1
        let id = generation
        debounceTask?.cancel()
        requestTask?.cancel()
        requestTask = nil
        appended = ""
        let delay = settings.autocomplete.predictsAhead ? 20 : settings.autocomplete.debounceMilliseconds
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self, !Task.isCancelled, self.generation == id,
                  !(self.isDictatingProvider?() ?? false) else { return }
            self.debounceTask = nil
            self.requestTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.predict(settings: settings)
                guard self.generation == id else { return }
                self.requestTask = nil
                // Coalesce keystrokes into one fresh request if the user diverged.
                if !self.appended.isEmpty && self.activeSuggestion == nil,
                   let latest = self.settingsProvider?(), latest.autocomplete.enabled {
                    self.scheduleDebouncedCompletion(settings: latest)
                }
            }
        }
    }

    private func predict(settings: OrraSettings) async {
        let target = AccessibilityBridge.captureFrontmostTarget()
        let auto = settings.autocomplete
        guard let pid = target.pid, AutocompleteEngine.isAppAllowed(
            bundleID: target.bundleID, autocompleteSettings: auto, userExcludedBundleIDs: settings.blockedBundleIDs()
        ) else { typedBuffer = ""; return }
        guard let seed = await readCursor(pid: pid, limit: auto.prefixLimit),
              !Task.isCancelled, appended.isEmpty,
              AutocompleteEngine.shouldTrigger(bundleID: target.bundleID, prefix: seed.prefix,
                autocompleteSettings: auto, userExcludedBundleIDs: settings.blockedBundleIDs()),
              AutocompleteEngine.canComplete(prefix: seed.prefix, suffix: seed.suffix)
        else { return }
        let style = AppContextResolver.resolveStyle(
            defaultStyle: settings.style, appAwareEnabled: settings.appAwareStylesEnabled,
            customRules: settings.appStyleRules, bundleID: target.bundleID, appName: target.appName
        )
        let keychain = self.keychain
        let localOnly = settings.localOnly
        let provider = await Task.detached(priority: .userInitiated) {
            try? AutocompleteEngine.makeProvider(settings: auto, localOnly: localOnly, secrets: keychain)
        }.value
        guard !Task.isCancelled, let provider else { return }
        var conversation: String?
        if auto.usesVisualContext {
            conversation = await visualContext.excerpt(for: seed, pid: pid)
            guard !Task.isCancelled, settingsProvider?().autocomplete == auto,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        }
        if conversation == nil && auto.usesLocalBaseModel && settings.includeScreenContext {
            conversation = await Task.detached(priority: .userInitiated) {
                AccessibilityBridge.visibleConversation(above: seed, pid: pid)
            }.value
            guard !Task.isCancelled, settingsProvider?().includeScreenContext == true,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        }
        let prompt = AutocompleteEngine.buildPrompt(
            prefix: seed.prefix, suffix: seed.suffix, appName: target.appName, windowTitle: seed.windowTitle,
            style: style, predictionLength: auto.predictionLength, localBaseModel: auto.usesLocalBaseModel,
            conversation: conversation
        )
        guard let raw = try? await provider.complete(prompt: prompt), !Task.isCancelled,
              let text = AutocompleteEngine.sanitizeSuggestion(raw, prefix: seed.prefix, predictionLength: auto.predictionLength)
        else { return }
        let extra = appended
        guard let cursor = await readCursor(pid: pid, limit: auto.prefixLimit), !Task.isCancelled,
              conversation == nil || auto.usesVisualContext || settingsProvider?().includeScreenContext == true,
              extra == appended, settingsProvider?().autocomplete == auto, !(isDictatingProvider?() ?? false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              seed.elementBox.matches(cursor.elementBox.element), seed.suffix == cursor.suffix,
              seed.caretLocation < 0 || cursor.caretLocation == seed.caretLocation + extra.utf16.count,
              let tail = AutocompleteEngine.remainingPrediction(text, prefix: seed.prefix, currentPrefix: cursor.prefix, appended: extra),
              let fitted = WordCompletion.finish(tail, prefix: cursor.prefix, suffix: cursor.suffix, localBaseModel: auto.usesLocalBaseModel)
        else { return }
        display(ActiveSuggestion(
            text: fitted, targetPID: pid, elementBox: cursor.elementBox,
            caretLocation: cursor.caretLocation, caretRectAX: cursor.caretRectAX,
            fieldRectAX: cursor.fieldRectAX,
            hasFollowingText: !cursor.suffix.prefix(while: { !$0.isNewline }).trimmingCharacters(in: .whitespaces).isEmpty
        ), key: auto.acceptKey)
    }
}

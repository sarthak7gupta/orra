import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import OrraCore

public struct TargetAppContext: Sendable, Equatable {
    public let pid: pid_t?
    public let appName: String?
    public let bundleID: String?

    public init(pid: pid_t?, appName: String?, bundleID: String? = nil) {
        self.pid = pid
        self.appName = appName
        self.bundleID = bundleID
    }
}

/// Thread-safe wrapper around an `AXUIElement` reference for identity (`CFEqual`) checks.
public final class AXElementBox: @unchecked Sendable {
    public let element: AXUIElement

    public init(_ element: AXUIElement) {
        self.element = element
    }

    public func matches(_ other: AXUIElement) -> Bool {
        CFEqual(element, other)
    }
}

public struct TextFieldCursorContext: Sendable {
    public let prefix: String
    public let suffix: String
    public let caretLocation: Int
    public let caretRectAX: CGRect?
    public let fieldRectAX: CGRect?
    public let windowTitle: String?
    public let elementBox: AXElementBox

    public init(
        prefix: String,
        suffix: String,
        caretLocation: Int,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?,
        windowTitle: String? = nil,
        elementBox: AXElementBox
    ) {
        self.prefix = prefix
        self.suffix = suffix
        self.caretLocation = caretLocation
        self.caretRectAX = caretRectAX
        self.fieldRectAX = fieldRectAX
        self.windowTitle = windowTitle
        self.elementBox = elementBox
    }
}

public enum InsertionOutcome: Equatable, Sendable {
    case pasted
    case notInserted(reason: String)
    case nothingToInsert
}

/// Reads selected text & opt-in screen context via PID-scoped AXUIElement (with 0.25s timeout,
/// bounded range reads, and fail-closed AXSecureTextField role+subrole checks), and inserts text
/// safely via verified native AX insertion or transient-marked clipboard-preserving Cmd+V.
public enum AccessibilityBridge {
    private static let maxSnapshotBytes = 10 * 1024 * 1024 // 10 MB cap to avoid stalling main thread
    private static let axTimeoutSeconds: Float = 0.25

    private static let nativeDirectInsertRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String
    ]

    private static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "io.alacritty",
        "dev.warp.warp-stable"
    ]

    private enum FocusedElementState {
        case safe(element: AXUIElement, role: String)
        case secure
        case unavailableOrMismatch
    }

    public static func isTrusted(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// True while the Home tab's test box has keyboard focus.
    @MainActor public static var testAreaFocused = false

    @MainActor
    public static func captureFrontmostTarget() -> TargetAppContext {
        let app = NSWorkspace.shared.frontmostApplication
        var bundleID = app?.bundleIdentifier
        // Orra blocks its own windows (API key fields). Its test box gets a distinct ID so typing features work there.
        if testAreaFocused, app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            bundleID = "app.orra.mac.test-area"
        }
        return TargetAppContext(
            pid: app?.processIdentifier,
            appName: app?.localizedName,
            bundleID: bundleID
        )
    }

    /// The window that owns keyboard focus in `pid`, used to keep a slow result out of another document or chat.
    static func focusedWindow(of pid: pid_t?) -> AXElementBox? {
        guard let pid, isTrusted(prompt: false) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeoutSeconds)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return AXElementBox(unsafeDowncast(ref, to: AXUIElement.self))
    }

    /// Queries the focused AXUIElement strictly scoped to `expectedPID`, verifying `AXUIElementGetPid`,
    /// enforcing a 0.25s messaging timeout, and failing closed on secure fields (`AXSecureTextField`).
    private static func inspectFocusedElement(expectedPID: pid_t) -> FocusedElementState {
        guard isTrusted(prompt: false) else { return .unavailableOrMismatch }

        let appElement = AXUIElementCreateApplication(expectedPID)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return .unavailableOrMismatch
        }

        let element = unsafeDowncast(focusedRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, axTimeoutSeconds)

        var actualPID: pid_t = 0
        guard AXUIElementGetPid(element, &actualPID) == .success, actualPID == expectedPID else {
            return .unavailableOrMismatch
        }

        // Check role (fail closed if unreadable).
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String else {
            return .unavailableOrMismatch
        }
        if role == (kAXSecureTextFieldSubrole as String) {
            return .secure
        }

        // Check subrole (Apple defines AXSecureTextField as kAXSecureTextFieldSubrole on AXTextField).
        // Fail closed on unexpected AX errors; allow .attributeUnsupported / .noValue for controls without subroles.
        var subroleRef: CFTypeRef?
        let subroleStatus = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        switch subroleStatus {
        case .success:
            if let subrole = subroleRef as? String, subrole == (kAXSecureTextFieldSubrole as String) {
                return .secure
            }
        case .attributeUnsupported, .noValue:
            break
        default:
            return .unavailableOrMismatch
        }

        return .safe(element: element, role: role)
    }

    /// Reads the currently selected text in `expectedPID` via Accessibility (never reads secure fields).
    /// Supports both standard Cocoa `kAXSelectedTextAttribute` and Chromium/Electron/WebKit `AXStringForTextMarkerRange`.
    /// The default reads one character past the edit limit, so a longer selection is refused, not cut.
    public static func readSelectedText(expectedPID: pid_t?, maxCharacters: Int = DictationProcessor.maxSelection + 1) -> String? {
        guard let pid = expectedPID,
              case .safe(let element, _) = inspectFocusedElement(expectedPID: pid) else {
            return nil
        }

        var selectedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        ) == .success,
           let selected = selectedRef as? String,
           !selected.isEmpty {
            return String(selected.prefix(maxCharacters))
        }

        // Chromium / Electron / WebKit fallback via AXSelectedTextMarkerRange.
        var markerRangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(
            element,
            "AXSelectedTextMarkerRange" as CFString,
            &markerRangeRef
        ) == .success,
           let markerRangeRef {
            var strRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                "AXStringForTextMarkerRange" as CFString,
                markerRangeRef,
                &strRef
            ) == .success,
               let selected = strRef as? String,
               !selected.isEmpty {
                return String(selected.prefix(maxCharacters))
            }
        }

        return nil
    }

    /// Reads opt-in nearby screen context (active window title + bounded focused text excerpt)
    /// strictly for `targetPID`. Suppresses the entire context (including window title) if focus
    /// is a secure field or PID cannot be verified. Uses bounded `kAXStringForRangeParameterizedAttribute`
    /// so large documents never stall the main thread.
    public static func readScreenContext(targetPID: pid_t?, maxCharacters: Int = 1_500) -> String? {
        guard let pid = targetPID else { return nil }
        let focusState = inspectFocusedElement(expectedPID: pid)
        switch focusState {
        case .secure, .unavailableOrMismatch:
            return nil
        case .safe(let element, _):
            var snippets: [String] = []

            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
            var windowRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
               let windowRef,
               CFGetTypeID(windowRef) == AXUIElementGetTypeID() {
                let window = unsafeDowncast(windowRef, to: AXUIElement.self)
                AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
                var titleRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
                   let title = titleRef as? String,
                   !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    snippets.append("Window: \(title.prefix(200))")
                }
            }

            if let excerpt = readBoundedTextTail(from: element, maxLength: 1_200),
               !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                snippets.append("Nearby text: \(excerpt)")
            }

            guard !snippets.isEmpty else { return nil }
            return String(snippets.joined(separator: "\n").prefix(maxCharacters))
        }
    }

    /// Reads bounded prefix & suffix around the collapsed text caret in `expectedPID`, plus caret/field rects
    /// for rendering inline ghost text (or a fallback anchored suggestion pill in Electron/web apps).
    /// Strictly skips `AXSecureTextField` and active non-empty text selections.
    public static func readCursorContext(
        expectedPID: pid_t?,
        maxPrefix: Int = 500,
        maxSuffix: Int = 200,
        fallbackPrefix: String? = nil
    ) -> TextFieldCursorContext? {
        guard let pid = expectedPID,
              case .safe(let element, _) = inspectFocusedElement(expectedPID: pid) else {
            return nil
        }

        let fieldRect = frame(of: element)
        let windowTitle = readFocusedWindowTitle(for: pid)

        var rangeRef: CFTypeRef?
        let hasRange = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        ) == .success

        if hasRange,
           let rangeRef,
           CFGetTypeID(rangeRef) == AXValueGetTypeID() {
            var selectedRange = CFRange(location: 0, length: 0)
            let axRangeVal = unsafeDowncast(rangeRef, to: AXValue.self)
            if AXValueGetValue(axRangeVal, .cfRange, &selectedRange) {
                guard selectedRange.length == 0, selectedRange.location > 0 else { return nil }
                let caretLoc = selectedRange.location
                let prefixStart = max(0, caretLoc - maxPrefix)
                let prefixLen = caretLoc - prefixStart

                let totalChars = characterCount(of: element) ?? caretLoc
                let suffixLen = max(0, min(maxSuffix, totalChars - caretLoc))

                if let prefix = readRange(from: element, location: prefixStart, length: prefixLen) {
                    let suffix = suffixLen > 0 ? (readRange(from: element, location: caretLoc, length: suffixLen) ?? "") : ""

                    let caretRect = readCaretRect(from: element, caretLocation: caretLoc)

                    return TextFieldCursorContext(
                        prefix: prefix,
                        suffix: suffix,
                        caretLocation: caretLoc,
                        caretRectAX: caretRect,
                        fieldRectAX: fieldRect,
                        windowTitle: windowTitle,
                        elementBox: AXElementBox(element)
                    )
                }
            }
        }

        // Chromium / Electron / WebKit fallback: try reading real text before the caret via AXTextMarker
        // before falling back to the local typedBuffer so edits to existing paragraphs have full context.
        if let markerPrefix = readTextMarkerPrefix(from: element, maxPrefix: maxPrefix) {
            guard !markerPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let markerCaretRect = readCaretRect(from: element, caretLocation: nil)
            return TextFieldCursorContext(
                prefix: markerPrefix,
                suffix: "",
                caretLocation: -1,
                caretRectAX: markerCaretRect,
                fieldRectAX: fieldRect,
                windowTitle: windowTitle,
                elementBox: AXElementBox(element)
            )
        }

        // Final fallback for custom Electron/web fields where neither AXSelectedTextRange nor AXTextMarker yields text.
        if let fb = fallbackPrefix, !fb.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let bounded = fb.count > maxPrefix ? String(fb.suffix(maxPrefix)) : fb
            let markerCaretRect = readCaretRect(from: element, caretLocation: nil)
            return TextFieldCursorContext(
                prefix: bounded,
                suffix: "",
                caretLocation: -1,
                caretRectAX: markerCaretRect,
                fieldRectAX: fieldRect,
                windowTitle: windowTitle,
                elementBox: AXElementBox(element)
            )
        }
        return nil
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
           AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let posRef, let sizeRef,
           CFGetTypeID(posRef) == AXValueGetTypeID(),
           CFGetTypeID(sizeRef) == AXValueGetTypeID() {
            var pos = CGPoint.zero
            var size = CGSize.zero
            let posVal = unsafeDowncast(posRef, to: AXValue.self)
            let sizeVal = unsafeDowncast(sizeRef, to: AXValue.self)
            if AXValueGetValue(posVal, .cgPoint, &pos),
               AXValueGetValue(sizeVal, .cgSize, &size),
               size.width > 10, size.height > 10 {
                return CGRect(origin: pos, size: size)
            }
        }
        return nil
    }

    /// Match the original editor to its focused window before requesting pixels.
    static func captureWindow(pid: pid_t, editor: AXElementBox, field: CGRect) -> CGRect? {
        guard case .safe(let element, let role) = inspectFocusedElement(expectedPID: pid),
              editor.matches(element), role == "AXTextArea" || role == "AXTextField",
              frame(of: element) == field else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let window = unsafeDowncast(ref, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
        var focused: CFTypeRef?
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, axTimeoutSeconds)
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFEqual(window, focused) else { return nil }
        return frame(of: window)
    }

    /// Sample visible, read-only text immediately above the composer. Hit testing
    /// avoids traversing the whole document (including off-screen chat history).
    static func visibleConversation(above cursor: TextFieldCursorContext, pid: pid_t) -> String? {
        guard let field = cursor.fieldRectAX, field.width >= 120,
              case .safe(let focus, let role) = inspectFocusedElement(expectedPID: pid),
              cursor.elementBox.matches(focus),
              role == "AXTextArea" || role == "AXTextField" else { return nil }

        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard let window = attribute(focus, kAXWindowAttribute) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.025)
        let deadline = ContinuousClock.now + .milliseconds(40)
        var lines: [String] = []
        var remaining = 900
        // Chat bubbles can be aligned to either side of the editor.
        scan: for offset in stride(from: 14, through: 420, by: 20) {
            for fraction in [0.18, 0.82] {
                guard !Task.isCancelled else { return nil }
                if ContinuousClock.now >= deadline || remaining == 0 || lines.count >= 8 { break scan }
                var hit: AXUIElement?
                let x = field.minX + field.width * fraction
                let y = field.minY - CGFloat(offset)
                guard AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &hit) == .success,
                      let hit else { continue }
                AXUIElementSetMessagingTimeout(hit, 0.025)
                var owner: pid_t = 0
                guard AXUIElementGetPid(hit, &owner) == .success, owner == pid,
                      attribute(hit, kAXRoleAttribute) as? String == "AXStaticText",
                      let hitWindow = attribute(hit, kAXWindowAttribute), CFEqual(window, hitWindow),
                      let parent = attribute(hit, kAXParentAttribute),
                      CFGetTypeID(parent) == AXUIElementGetTypeID() else { continue }
                let container = unsafeDowncast(parent, to: AXUIElement.self)
                AXUIElementSetMessagingTimeout(container, 0.025)
                guard let parentRole = attribute(container, kAXRoleAttribute) as? String,
                      !["AXButton", "AXToolbar", "AXWindow", "AXMenuItem"].contains(parentRole),
                      let value = attribute(hit, kAXValueAttribute) as? String else { continue }
                let line = value.suffix(450).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                guard line != cursor.windowTitle, line.count >= 4, line.contains(where: \.isLetter), !lines.contains(line) else { continue }
                lines.append(String(line.suffix(remaining)))
                remaining -= min(line.count, remaining)
            }
        }
        return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
    }

    private static func readFocusedWindowTitle(for pid: pid_t) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef,
              CFGetTypeID(windowRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = unsafeDowncast(windowRef, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String else {
            return nil
        }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : String(clean.prefix(120))
    }

    /// Reads bounded text immediately preceding the collapsed caret in Chromium / Electron / WebKit editors
    /// via `AXSelectedTextMarkerRange` + `AXStartTextMarker` + `AXStringForTextMarkerRange`.
    private static func readTextMarkerPrefix(from element: AXUIElement, maxPrefix: Int) -> String? {
        var current: AXUIElement? = element
        for _ in 0..<8 {
            guard let node = current else { break }
            var selectedRangeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, "AXSelectedTextMarkerRange" as CFString, &selectedRangeRef) == .success,
               let selectedRangeRef {
                // Skip if user currently has non-empty text selected.
                var selectedStrRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    node,
                    "AXStringForTextMarkerRange" as CFString,
                    selectedRangeRef,
                    &selectedStrRef
                ) == .success,
                   let selectedStr = selectedStrRef as? String,
                   !selectedStr.isEmpty {
                    return "" // Explicit selection. Suppress typed-buffer fallback.
                }

                var caretMarkerRef: CFTypeRef?
                var startMarkerRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    node,
                    "AXStartTextMarkerForTextMarkerRange" as CFString,
                    selectedRangeRef,
                    &caretMarkerRef
                ) == .success,
                   AXUIElementCopyAttributeValue(node, "AXStartTextMarker" as CFString, &startMarkerRef) == .success,
                   let caretMarkerRef,
                   let startMarkerRef {
                    let pair: CFArray = [startMarkerRef, caretMarkerRef] as CFArray
                    var prefixRangeRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        node,
                        "AXTextMarkerRangeForUnorderedTextMarkers" as CFString,
                        pair,
                        &prefixRangeRef
                    ) == .success,
                       let prefixRangeRef {
                        var strRef: CFTypeRef?
                        if AXUIElementCopyParameterizedAttributeValue(
                            node,
                            "AXStringForTextMarkerRange" as CFString,
                            prefixRangeRef,
                            &strRef
                        ) == .success,
                           let full = strRef as? String,
                           !full.isEmpty {
                            return full.count > maxPrefix ? String(full.suffix(maxPrefix)) : full
                        }
                    }
                }
            }

            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXWebArea" || role == (kAXWindowRole as String) {
                break
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            let parent = unsafeDowncast(parentRef, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(parent, axTimeoutSeconds)
            current = parent
        }
        return nil
    }

    /// Where the selection ends, in screen (AX top-left) coordinates.
    static func selectionEndRect(expectedPID pid: pid_t) -> CGRect? {
        guard case .safe(let element, _) = inspectFocusedElement(expectedPID: pid) else { return nil }
        var ref: CFTypeRef?
        var range = CFRange()
        var end: Int?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &ref) == .success,
           let ref, CFGetTypeID(ref) == AXValueGetTypeID(),
           AXValueGetValue(unsafeDowncast(ref, to: AXValue.self), .cfRange, &range) {
            end = range.location + range.length
        }
        return readCaretRect(from: element, caretLocation: end)
    }

    /// Reads the exact caret bounding box in screen (AX top-left) coordinates.
    /// Tries standard Cocoa `AXBoundsForRange` first (1-char and 0-len ranges), then Chromium/Electron/WebKit
    /// `AXSelectedTextMarkerRange` + `AXBoundsForTextMarkerRange` (walking up to `AXWebArea` and falling back
    /// to a 1-character preceding marker range when collapsed markers return zero height).
    private static func readCaretRect(from element: AXUIElement, caretLocation: Int?) -> CGRect? {
        if let caretLoc = caretLocation {
            let candidates: [CFRange] = [
                CFRange(location: max(0, caretLoc - 1), length: 1),
                CFRange(location: caretLoc, length: 0)
            ]
            for candidate in candidates {
                var range = candidate
                if let rangeAX = AXValueCreate(.cfRange, &range) {
                    var boundsRef: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(
                        element,
                        kAXBoundsForRangeParameterizedAttribute as CFString,
                        rangeAX,
                        &boundsRef
                    ) == .success,
                       let rect = extractValidCaretRect(from: boundsRef) {
                        return rect
                    }
                }
            }
        }

        // Chromium / Electron / WebKit AXTextMarker caret bounds.
        // Walk up through ancestors (up to AXWebArea) because Electron/Lexical/ProseMirror often expose
        // AXSelectedTextMarkerRange and AXBoundsForTextMarkerRange on the AXWebArea rather than the leaf node.
        var current: AXUIElement? = element
        for _ in 0..<8 {
            guard let node = current else { break }
            if let rect = readTextMarkerCaretRect(from: node) {
                return rect
            }
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String,
               role == "AXWebArea" || role == (kAXWindowRole as String) {
                break
            }
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                break
            }
            let parent = unsafeDowncast(parentRef, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(parent, axTimeoutSeconds)
            current = parent
        }
        return nil
    }

    private static func readTextMarkerCaretRect(from element: AXUIElement) -> CGRect? {
        var markerRangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            "AXSelectedTextMarkerRange" as CFString,
            &markerRangeRef
        ) == .success,
              let markerRangeRef else {
            return nil
        }

        // 1. Direct bounds on the selected marker range.
        var boundsRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXBoundsForTextMarkerRange" as CFString,
            markerRangeRef,
            &boundsRef
        ) == .success,
           let rect = extractValidCaretRect(from: boundsRef) {
            return rect
        }

        // 2. Collapsed marker ranges in Chromium/Electron often return zero height; step 1 character back
        // to measure the bounding box of the character immediately before the caret.
        var endMarkerRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXEndTextMarkerForTextMarkerRange" as CFString,
            markerRangeRef,
            &endMarkerRef
        ) == .success,
              let endMarkerRef else {
            return nil
        }

        var prevMarkerRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXPreviousTextMarkerForTextMarker" as CFString,
            endMarkerRef,
            &prevMarkerRef
        ) == .success,
              let prevMarkerRef else {
            return nil
        }

        let pair: CFArray = [prevMarkerRef, endMarkerRef] as CFArray
        var charRangeRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXTextMarkerRangeForUnorderedTextMarkers" as CFString,
            pair,
            &charRangeRef
        ) == .success,
              let charRangeRef else {
            return nil
        }

        var charBoundsRef: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXBoundsForTextMarkerRange" as CFString,
            charRangeRef,
            &charBoundsRef
        ) == .success,
           let rect = extractValidCaretRect(from: charBoundsRef) {
            return rect
        }

        return nil
    }

    private static func extractValidCaretRect(from value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        let axVal = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetValue(axVal, .cgRect, &rect),
              rect.height > 2, rect.height < 120,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              (rect.origin.x != 0 || rect.origin.y != 0) else {
            return nil
        }
        return rect
    }

    /// Fail-closed insertion specifically for Tab autocomplete:
    /// Requires a verified `.safe` focused AX element in `expectedTargetPID` matching `expectedElement` (`CFEqual`)
    /// at the exact `expectedCaretLocation` with a collapsed selection. Silently aborts on any uncertainty.
    @MainActor
    public static func insertAutocomplete(
        _ text: String,
        expectedTargetPID: pid_t,
        expectedElement: AXElementBox,
        expectedCaretLocation: Int
    ) -> Bool {
        guard !text.isEmpty,
              isTrusted(prompt: false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedTargetPID,
              case .safe(let element, _) = inspectFocusedElement(expectedPID: expectedTargetPID),
              expectedElement.matches(element) else {
            return false
        }

        // Verify caret has not moved and no selection was created since suggestion was generated
        // (skipped only when caretLocation == -1 for Electron/web fields without AXSelectedTextRange).
        if expectedCaretLocation >= 0 {
            var rangeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
                  let rangeRef,
                  CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
                return false
            }
            var currentRange = CFRange(location: 0, length: 0)
            let axRangeVal = unsafeDowncast(rangeRef, to: AXValue.self)
            guard AXValueGetValue(axRangeVal, .cfRange, &currentRange),
                  currentRange.length == 0,
                  currentRange.location == expectedCaretLocation else {
                return false
            }
        }

        // A single Unicode key pair commits the accepted word without a paste.
        return sendReplacement(deleteCount: 0, replacement: text, to: element, pid: expectedTargetPID)
    }

    /// Tag placed on synthetic CGEvents posted by Orra so our global event tap ignores them.
    public static let syntheticEventTag: Int64 = 0x4F525241

    /// Fail-closed word replacement for local auto-correct and Backspace-undo.
    /// Verifies frontmost PID and `.safe` AX element (never touches `AXSecureTextField`).
    /// Deletes `deleteCount` characters before the caret and inserts `replacement` using tagged Unicode keystrokes, without touching the clipboard.
    @MainActor
    public static func replacePrecedingCharacters(
        deleteCount: Int,
        replacement: String,
        expectedTargetPID: pid_t
    ) -> Bool {
        guard deleteCount > 0,
              !replacement.isEmpty,
              isTrusted(prompt: false),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedTargetPID,
              case .safe(let element, _) = inspectFocusedElement(expectedPID: expectedTargetPID) else {
            return false
        }

        return sendReplacement(deleteCount: deleteCount, replacement: replacement, to: element, pid: expectedTargetPID)
    }

    @MainActor
    private static func sendReplacement(
        deleteCount: Int, replacement: String, to element: AXUIElement, pid: pid_t
    ) -> Bool {
        // Prepare the entire edit before deleting anything.
        guard let events = replacementEvents(deleteCount: deleteCount, replacement: replacement),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              case .safe(let current, _) = inspectFocusedElement(expectedPID: pid),
              CFEqual(element, current) else { return false }
        for event in events {
            event.postToPid(pid)
        }
        return true
    }

    static func replacementEvents(deleteCount: Int, replacement: String) -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        var events: [CGEvent] = []
        func appendKey(_ code: CGKeyCode, units: [UniChar] = []) -> Bool {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
                    return false
                }
                event.flags = []
                event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
                if !units.isEmpty {
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                events.append(event)
            }
            return true
        }
        if deleteCount == 0 {
            guard appendKey(0, units: Array(replacement.utf16)) else { return nil }
            return events
        }
        // Autocorrect and undo retain their existing per-character replacement.
        for _ in 0..<deleteCount {
            guard appendKey(CGKeyCode(kVK_Delete)) else { return nil }
        }
        for character in replacement {
            let units = Array(character.utf16)
            guard units.count <= 20, appendKey(0, units: units) else { return nil }
        }
        return events
    }

    private static func readRange(from element: AXUIElement, location: Int, length: Int) -> String? {
        guard length > 0 else { return "" }
        var cfRange = CFRange(location: location, length: length)
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var textRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            axRange,
            &textRef
        ) == .success, let str = textRef as? String else {
            return nil
        }
        return str
    }

    /// Reads at most `maxLength` trailing characters via parameterized range query (never pulls multi-MB `kAXValue`).
    private static func readBoundedTextTail(from element: AXUIElement, maxLength: Int) -> String? {
        var countRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success,
           let total = (countRef as? NSNumber)?.intValue,
           total > 0 {
            let length = min(total, maxLength)
            let location = max(0, total - length)
            var cfRange = CFRange(location: location, length: length)
            if let axRange = AXValueCreate(.cfRange, &cfRange) {
                var textRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    element,
                    kAXStringForRangeParameterizedAttribute as CFString,
                    axRange,
                    &textRef
                ) == .success, let str = textRef as? String {
                    return str
                }
            }
            // Skip unbounded kAXValueAttribute fallback if buffer is huge.
            if total > 4_000 {
                return nil
            }
        }

        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let text = valueRef as? String else {
            return nil
        }
        return text.count > maxLength ? String(text.suffix(maxLength)) : text
    }

    /// Web editors can report a successful AX write without firing an input event.
    /// Only use direct insertion when we reach a native window within the lookup
    /// budget. A deeply nested editor may have its AXWebArea well beyond it.
    private static func hasNativeWindowAncestor(_ element: AXUIElement) -> Bool {
        var current = element
        for _ in 0..<8 {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parentRef,
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
                return false
            }
            let parent = unsafeDowncast(parentRef, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(parent, axTimeoutSeconds)
            var roleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(parent, kAXRoleAttribute as CFString, &roleRef) == .success,
                  let role = roleRef as? String else { return false }
            if role == "AXWebArea" { return false }
            if role == kAXWindowRole as String { return true }
            current = parent
        }
        return false
    }

    private static func characterCount(of element: AXUIElement) -> Int? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &ref) == .success,
              let num = ref as? NSNumber else {
            return nil
        }
        return num.intValue
    }

    private enum DirectInsertion { case inserted, unsupported, uncertain }

    private static func directAXInsert(
        _ text: String,
        element: AXUIElement,
        role: String,
        bundleID: String?
    ) -> DirectInsertion {
        guard nativeDirectInsertRoles.contains(role) else { return .unsupported }
        if let bundleID = bundleID?.lowercased(), terminalBundleIDs.contains(bundleID) {
            return .unsupported
        }
        guard hasNativeWindowAncestor(element) else { return .unsupported }

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return .unsupported
        }

        // A successful AX write can precede the updated character count. A timeout
        // can also arrive after the edit. Never replay either write with Cmd+V.
        switch AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) {
        case .success: return .inserted
        case .attributeUnsupported, .notImplemented: return .unsupported
        default: return .uncertain
        }
    }

    /// Inserts text into the captured target app via verified direct AX insertion or tagged Unicode keystrokes.
    /// - Validates Accessibility permission, target PID, and secure-field safety before mutating.
    /// - Blocked dictation stays in History. Only an explicit Copy should expose it.
    /// - Never touches the clipboard.
    @MainActor
    public static func insertText(
        _ text: String,
        pressEnter: Bool,
        expectedTargetPID: pid_t?,
        expectedBundleID: String? = nil,
        expectedWindow: AXElementBox? = nil,
        expectedSelection: String? = nil
    ) -> InsertionOutcome {
        guard !text.isEmpty || pressEnter else { return .nothingToInsert }

        if !isTrusted(prompt: false) {
            return .notInserted(reason: "Accessibility off")
        }

        // Fail closed if we don't have a known matching target PID.
        guard let targetPID = expectedTargetPID,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID else {
            return .notInserted(reason: "App changed")
        }
        // Apps that never exposed a window cannot be checked; one that did must still match.
        func windowUnchanged() -> Bool {
            guard let expectedWindow else { return true }
            guard let current = focusedWindow(of: targetPID) else { return false }
            return expectedWindow.matches(current.element)
        }
        guard windowUnchanged() else { return .notInserted(reason: "Window changed") }
        // A rewrite replaces the selection it was made from, never a newer one.
        if let expectedSelection, readSelectedText(expectedPID: targetPID) != expectedSelection {
            return .notInserted(reason: "Selection changed")
        }

        // Inspect focused element to block auto-paste into password fields and try verified direct AX insert.
        let focusState = inspectFocusedElement(expectedPID: targetPID)
        if case .secure = focusState {
            return .notInserted(reason: "Secure field")
        }
        // The field cannot be read, but macOS says a password is being typed somewhere.
        if case .unavailableOrMismatch = focusState, IsSecureEventInputEnabled() {
            return .notInserted(reason: "Secure field")
        }

        if !text.isEmpty,
           case .safe(let element, let role) = focusState {
            switch directAXInsert(text, element: element, role: role, bundleID: expectedBundleID) {
            case .unsupported: break
            case .uncertain: return .notInserted(reason: "Check insertion")
            case .inserted:
                if pressEnter {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID, windowUnchanged() else { return }
                        sendKeyCombo(keyCode: CGKeyCode(kVK_Return), flags: [])
                    }
                }
                return .pasted
            }
        }

        if !text.isEmpty {
            guard let events = typingEvents(for: text) else {
                return .notInserted(reason: "Typing failed")
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID, windowUnchanged() else {
                return .notInserted(reason: "App changed")
            }
            for event in events {
                event.post(tap: .cghidEventTap)
            }
        }
        if pressEnter {
            DispatchQueue.main.asyncAfter(deadline: .now() + (text.isEmpty ? 0 : 0.15)) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetPID, windowUnchanged() else { return }
                sendKeyCombo(keyCode: CGKeyCode(kVK_Return), flags: [])
            }
        }
        return .pasted
    }

    /// Types text as Unicode keystroke pairs of up to 20 UTF-16 units each, never splitting a character.
    /// Line breaks become Shift+Return so chat apps insert a newline instead of sending.
    static func typingEvents(for text: String) -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        var events: [CGEvent] = []
        func appendKey(_ code: CGKeyCode, units: [UniChar], flags: CGEventFlags = []) -> Bool {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return false }
                event.flags = flags
                event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
                if !units.isEmpty {
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                events.append(event)
            }
            return true
        }
        var chunk: [UniChar] = []
        func flush() -> Bool {
            defer { chunk.removeAll() }
            return chunk.isEmpty || appendKey(0, units: chunk)
        }
        for character in text {
            if character.isNewline {
                guard flush(), appendKey(CGKeyCode(kVK_Return), units: [], flags: .maskShift) else { return nil }
                continue
            }
            let units = Array(character.utf16)
            guard units.count <= 20 else { return nil }
            if chunk.count + units.count > 20, !flush() { return nil }
            chunk += units
        }
        guard flush() else { return nil }
        return events
    }

    private static func sendKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

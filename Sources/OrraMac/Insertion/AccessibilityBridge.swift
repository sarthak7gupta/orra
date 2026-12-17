import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Reads selected text via AXUIElement (skipping AXSecureTextField) and inserts text
/// safely with full NSPasteboard save/restore and race-free optional Return key.
public enum AccessibilityBridge {
    public static func isTrusted(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func frontmostAppName() -> String? {
        NSWorkspace.shared.frontmostApplication?.localizedName
    }

    /// Reads the currently selected text in the frontmost application via Accessibility.
    /// Hard-skips password / secure text fields (`AXSecureTextField`).
    public static func readSelectedText(maxCharacters: Int = 12_000) -> String? {
        guard isTrusted(prompt: false) else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        ) == .success, let focusedRef else {
            return nil
        }

        let element = focusedRef as! AXUIElement

        // Never inspect secure password fields.
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String,
           role == "AXSecureTextField" {
            return nil
        }

        var selectedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedRef
        ) == .success,
              let selected = selectedRef as? String,
              !selected.isEmpty else {
            return nil
        }

        return String(selected.prefix(maxCharacters))
    }

    /// Inserts text into the active app via Cmd+V, optionally saving & restoring NSPasteboard
    /// and sending Return after a safe post-paste delay.
    @MainActor
    public static func insertText(
        _ text: String,
        pressEnter: Bool,
        preserveClipboard: Bool
    ) {
        guard !text.isEmpty || pressEnter else { return }

        let pasteboard = NSPasteboard.general
        let savedItems: [[NSPasteboard.PasteboardType: Data]] = preserveClipboard
            ? snapshotPasteboard(pasteboard)
            : []

        if !text.isEmpty {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            let changeCountAfterSet = pasteboard.changeCount

            sendKeyCombo(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)

            if pressEnter {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.085) {
                    sendKeyCombo(keyCode: CGKeyCode(kVK_Return), flags: [])
                }
            }

            if preserveClipboard && !savedItems.isEmpty {
                let restoreDelay: TimeInterval = pressEnter ? 0.24 : 0.18
                DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                    // Only restore if the user hasn't copied something else in the meantime.
                    guard pasteboard.changeCount == changeCountAfterSet else { return }
                    restorePasteboard(pasteboard, items: savedItems)
                }
            }
        } else if pressEnter {
            sendKeyCombo(keyCode: CGKeyCode(kVK_Return), flags: [])
        }
    }

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    private static func restorePasteboard(
        _ pasteboard: NSPasteboard,
        items: [[NSPasteboard.PasteboardType: Data]]
    ) {
        pasteboard.clearContents()
        let restored: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }

    private static func sendKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}

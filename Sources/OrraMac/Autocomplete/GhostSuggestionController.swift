import AppKit
import OrraCore
import SwiftUI

@MainActor
@Observable
public final class GhostSuggestionModel {
    public var text: String = ""
    public var acceptBadge: String = "⇥"
    public var isVisible: Bool = false
    public var isInlineAtCaret: Bool = false
}

/// Non-activating floating NSPanel that displays context-aware ghost completion text
/// positioned cleanly below the active caret line (or anchored to the focused text field
/// when `AXBoundsForRange` is unavailable in Electron/web apps).
@MainActor
public final class GhostSuggestionController {
    private var panel: NSPanel?
    public let model = GhostSuggestionModel()

    public init() {}

    public func show(
        suggestion: String,
        acceptKey: AutocompleteAcceptKey,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?
    ) {
        model.text = suggestion
        model.acceptBadge = acceptKey.badgeSymbol
        model.isVisible = true
        model.isInlineAtCaret = caretRectAX != nil

        let panel = ensurePanel()
        let font = NSFont.systemFont(ofSize: 13.5)
        let measured = (suggestion as NSString).size(withAttributes: [.font: font]).width
        let estimatedWidth = min(440, max(96, ceil(measured) + 46))
        let height: CGFloat = caretRectAX != nil ? 24 : 30
        panel.setContentSize(NSSize(width: estimatedWidth, height: height))

        let origin = computeAppKitOrigin(
            panelSize: NSSize(width: estimatedWidth, height: height),
            caretRectAX: caretRectAX,
            fieldRectAX: fieldRectAX
        )
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
    }

    public func hide() {
        model.isVisible = false
        model.text = ""
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 32),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: GhostSuggestionView(model: model))
        hosting.frame = panel.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
        return panel
    }

    /// Converts Accessibility top-left screen coordinates to AppKit bottom-left coordinates
    /// and places the pill just below the caret line so it never obscures text after the cursor.
    private func computeAppKitOrigin(
        panelSize: NSSize,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?
    ) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900

        var candidate: NSPoint?
        var caretFlipY: CGFloat?
        if let caret = caretRectAX {
            // Cotabby-style inline placement right at the caret line!
            let inlineY = primaryHeight - caret.maxY + (caret.height - panelSize.height) / 2
            let aboveY = primaryHeight - caret.minY + 4
            candidate = NSPoint(x: caret.maxX + 2, y: inlineY)
            caretFlipY = aboveY
        } else if let field = fieldRectAX {
            let appKitY = primaryHeight - field.minY + 6
            candidate = NSPoint(x: field.minX, y: appKitY)
        }

        let targetScreen: NSScreen?
        if let pt = candidate {
            targetScreen = NSScreen.screens.first { $0.frame.contains(pt) } ?? NSScreen.main
        } else {
            let mouse = NSEvent.mouseLocation
            targetScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        }

        guard let visible = targetScreen?.visibleFrame else {
            return candidate ?? NSPoint(x: 200, y: 200)
        }

        var raw = candidate ?? NSPoint(x: visible.midX - panelSize.width / 2, y: visible.minY + 92)
        // Flip above the caret line when near the bottom of the screen (e.g. Slack/Messages input boxes).
        if let aboveY = caretFlipY, raw.y < visible.minY + 8 {
            raw.y = aboveY
        }
        let clampedX = min(max(visible.minX + 8, raw.x), visible.maxX - panelSize.width - 8)
        let clampedY = min(max(visible.minY + 8, raw.y), visible.maxY - panelSize.height - 8)
        return NSPoint(x: clampedX, y: clampedY)
    }
}

private struct GhostSuggestionView: View {
    let model: GhostSuggestionModel

    var body: some View {
        HStack(spacing: 5) {
            Text(model.text)
                .font(.system(size: 13.5))
                .foregroundStyle(Color.secondary.opacity(0.78))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(model.acceptBadge)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.secondary.opacity(0.85))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 3.5))
        }
        .padding(.horizontal, model.isInlineAtCaret ? 2 : 8)
        .padding(.vertical, model.isInlineAtCaret ? 1 : 4)
        .background {
            if !model.isInlineAtCaret {
                RoundedRectangle(cornerRadius: 6)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(Color.secondary.opacity(0.22), lineWidth: 1)
                    )
            }
        }
    }
}

import AppKit
import OrraCore
import SwiftUI

@MainActor
@Observable
public final class GhostSuggestionModel {
    public var text: String = ""
    public var acceptBadge: String = "⇥"
    public var isVisible: Bool = false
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

        let panel = ensurePanel()
        let font = NSFont.systemFont(ofSize: 12.5)
        let measured = (suggestion as NSString).size(withAttributes: [.font: font]).width
        let estimatedWidth = min(440, max(120, ceil(measured) + 58))
        let height: CGFloat = 32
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
        panel.hasShadow = true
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
        HStack(spacing: 6) {
            Text(model.text)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(model.acceptBadge)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.black.opacity(0.76))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                )
        )
    }
}

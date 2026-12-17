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
/// anchored right beside the active caret (when `AXBoundsForRange` is available)
/// or gracefully anchored to the focused text field in Electron/web apps.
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
        let estimatedWidth = min(440, max(120, CGFloat(suggestion.count) * 7.2 + 54))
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
        panel.level = .floating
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
    /// and clamps cleanly within the active screen's visible frame.
    private func computeAppKitOrigin(
        panelSize: NSSize,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?
    ) -> NSPoint {
        // Primary display height defines the global AX-to-AppKit Y-flip origin on macOS.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900

        var candidate: NSPoint?
        if let caret = caretRectAX {
            let appKitY = primaryHeight - caret.maxY - 4
            candidate = NSPoint(x: caret.maxX + 6, y: appKitY)
        } else if let field = fieldRectAX {
            // Fallback anchor: just below the bottom-left of the focused text field.
            let appKitY = primaryHeight - field.maxY - panelSize.height - 6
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

        let raw = candidate ?? NSPoint(x: visible.midX - panelSize.width / 2, y: visible.minY + 92)
        let clampedX = min(max(visible.minX + 8, raw.x), visible.maxX - panelSize.width - 8)
        let clampedY = min(max(visible.minY + 8, raw.y), visible.maxY - panelSize.height - 8)
        return NSPoint(x: clampedX, y: clampedY)
    }
}

private struct GhostSuggestionView: View {
    let model: GhostSuggestionModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.text)
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(model.acceptBadge)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.black.opacity(0.84))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 1)
                )
        )
    }
}

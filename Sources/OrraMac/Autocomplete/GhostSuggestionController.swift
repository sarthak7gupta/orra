import AppKit
import OrraCore
import SwiftUI

@MainActor
@Observable
public final class GhostSuggestionModel {
    public var text: String = ""
    public var acceptBadge: String = "⇥"
    public var acceptLabel: String = "TAB"
    public var fontSize: CGFloat = 14.5
    public var isVisible: Bool = false
    public var isInlineAtCaret: Bool = false
}

/// Non-activating floating NSPanel that renders Cotabby-style inline ghost text directly at
/// the caret baseline, paired with a compact `⇥ | TAB` indicator pill tucked beneath the caret.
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
        let isInline = caretRectAX != nil
        // Derive font size from the editor's actual caret height so ghost text matches the line seamlessly.
        let derivedFontSize: CGFloat
        if let caret = caretRectAX, caret.height >= 12, caret.height <= 32 {
            derivedFontSize = min(18, max(13, round(caret.height * 0.74 * 2) / 2))
        } else {
            derivedFontSize = 14.5
        }

        model.text = suggestion
        model.acceptBadge = acceptKey.badgeSymbol
        model.acceptLabel = switch acceptKey {
        case .tab: "TAB"
        case .rightArrow: "→"
        case .optionTab: "⌥TAB"
        }
        model.fontSize = derivedFontSize
        model.isVisible = true
        model.isInlineAtCaret = isInline

        let panel = ensurePanel()
        let font = NSFont.systemFont(ofSize: derivedFontSize)
        let measured = (suggestion as NSString).size(withAttributes: [.font: font]).width
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let badgeRowHeight: CGFloat = isInline ? 22 : 0
        let estimatedWidth = min(480, max(96, ceil(measured) + (isInline ? 16 : 64)))
        let height: CGFloat = isInline ? (lineHeight + 3 + badgeRowHeight) : 30
        panel.setContentSize(NSSize(width: estimatedWidth, height: height))

        let origin = computeAppKitOrigin(
            panelSize: NSSize(width: estimatedWidth, height: height),
            lineHeight: lineHeight,
            badgeRowHeight: badgeRowHeight,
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
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 44),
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

    /// Converts Accessibility top-left screen coordinates to AppKit bottom-left coordinates.
    /// Aligns the top row (ghost text) flush with the editor's caret baseline, with the `⇥ | TAB`
    /// badge sitting cleanly below the caret line.
    private func computeAppKitOrigin(
        panelSize: NSSize,
        lineHeight: CGFloat,
        badgeRowHeight: CGFloat,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?
    ) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 900

        var candidate: NSPoint?
        var caretFlipY: CGFloat?
        if let caret = caretRectAX {
            // In AppKit (Y grows upward), caret's bottom edge is `primaryHeight - caret.maxY`.
            // The ghost text sits in the TOP portion of the panel (above `badgeRowHeight + 3`),
            // so we shift the panel down by `badgeRowHeight + 3` so the text row aligns to the caret's baseline.
            let caretBottomAppKit = primaryHeight - caret.maxY
            let verticalCenterOffset = (caret.height - lineHeight) / 2
            let textRowBottomY = caretBottomAppKit + verticalCenterOffset - 1.5
            let panelOriginY = textRowBottomY - (badgeRowHeight + 3)
            let aboveY = primaryHeight - caret.minY + 4
            candidate = NSPoint(x: caret.maxX, y: panelOriginY)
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
        if model.isInlineAtCaret {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.text)
                    .font(.system(size: model.fontSize))
                    .foregroundStyle(Color.secondary.opacity(0.68))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)

                // Cotabby-style compact floating accept indicator tucked below the caret.
                HStack(spacing: 4) {
                    Text(model.acceptBadge)
                        .font(.system(size: 9.5, weight: .bold))
                    Rectangle()
                        .fill(Color.black.opacity(0.28))
                        .frame(width: 1, height: 9)
                    Text(model.acceptLabel)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.4)
                }
                .foregroundStyle(Color.black.opacity(0.88))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Color(red: 1.0, green: 0.49, blue: 0.34),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .shadow(color: Color.black.opacity(0.22), radius: 3, y: 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            HStack(spacing: 6) {
                Text(model.text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(Color.secondary.opacity(0.82))
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 3) {
                    Text(model.acceptBadge)
                        .font(.system(size: 9, weight: .bold))
                    Text(model.acceptLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(Color.black.opacity(0.88))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    Color(red: 1.0, green: 0.49, blue: 0.34),
                    in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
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

import AppKit
import OrraCore
import SwiftUI

@MainActor
@Observable
public final class GhostSuggestionModel {
    public var text: String = ""
    public var acceptLabel: String = "Tab"
    public var fontSize: CGFloat = 14.5
    public var isVisible: Bool = false
    public var isInlineAtCaret: Bool = false
}

/// A non-activating overlay at the caret. Float below a line that already contains text.
@MainActor
public final class GhostSuggestionController {
    private var panel: NSPanel?
    public let model = GhostSuggestionModel()

    public init() {}

    static func fontSize(at caret: CGRect?) -> CGFloat {
        guard let caret, (12...32).contains(caret.height) else { return 14.5 }
        return min(22, max(12, round(caret.height * 0.78 * 2) / 2))
    }

    public func show(
        suggestion: String,
        acceptKey: AutocompleteAcceptKey,
        caretRectAX: CGRect?,
        fieldRectAX: CGRect?,
        hasFollowingText: Bool = false
    ) {
        model.text = suggestion
        model.acceptLabel = switch acceptKey {
        case .tab: "Tab"
        case .rightArrow: "→"
        case .optionTab: "⌥Tab"
        }
        model.fontSize = Self.fontSize(at: caretRectAX)
        model.isVisible = true
        let font = NSFont.systemFont(ofSize: model.fontSize)
        let advance = (suggestion as NSString).size(withAttributes: [.font: font]).width
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
        let anchor = caretRectAX ?? fieldRectAX
        let point = anchor.map { CGPoint(x: $0.maxX, y: screenTop - $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame.insetBy(dx: 6, dy: 6) else { hide(); return }
        let available = min(visible.maxX, fieldRectAX?.maxX ?? visible.maxX) - point.x
        let width = max(80, ceil(advance) + (acceptKey == .optionTab ? 61 : 50))
        let inline = caretRectAX != nil && !hasFollowingText && available >= width
        model.isInlineAtCaret = inline
        let size = NSSize(width: min(visible.width, width + (inline ? 0 : 20)),
                          height: max(20, lineHeight) + (inline ? 2 : 12))
        var x = caretRectAX?.maxX ?? fieldRectAX?.minX ?? point.x
        var y = point.y - size.height / 2
        if !inline {
            y = (anchor.map { screenTop - $0.maxY } ?? point.y) - size.height - 4
            if y < visible.minY { y = (anchor.map { screenTop - $0.minY } ?? point.y) + 4 }
            x = min(x, visible.maxX - size.width)
        }
        let panel = ensurePanel()
        panel.setFrame(NSRect(origin: NSPoint(x: max(visible.minX, x),
            y: max(visible.minY, min(y, visible.maxY - size.height))), size: size), display: true)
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

}

private struct GhostSuggestionView: View {
    let model: GhostSuggestionModel

    var body: some View {
        HStack(spacing: 7) {
            Text(verbatim: model.text)
                .font(.system(size: model.fontSize))
                .foregroundStyle(model.isInlineAtCaret ? Color(white: 0.56) : Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(model.acceptLabel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color(white: 0.22).opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
                .fixedSize()
        }
        .padding(.horizontal, model.isInlineAtCaret ? 0 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .modifier(GhostBackground(isVisible: !model.isInlineAtCaret))
    }
}

/// Inline ghost text sits in the user's document, so only the detached bubble gets glass.
private struct GhostBackground: ViewModifier {
    let isVisible: Bool

    func body(content: Content) -> some View {
        if isVisible {
            let shape = RoundedRectangle(cornerRadius: 10)
            content
                .floatingGlass(in: shape) { shape.fill(.regularMaterial) }
                .overlay(shape.strokeBorder(.secondary.opacity(0.32)))
        } else {
            content
        }
    }
}

import AppKit
import SwiftUI

public enum PillDisplayState: Equatable {
    case hidden
    case listening(handsFree: Bool, stopKeyLabel: String = "Fn")
    case transcribing
    case polishing
    case editing
    case notice(String)
    case error(String)
}

@MainActor
@Observable
public final class FloatingPillModel {
    public var state: PillDisplayState = .hidden
    public var level: Float = 0
    public var barHeights: [CGFloat] = Array(repeating: 4, count: 9)

    public func updateLevel(_ newLevel: Float) {
        level = newLevel
        var next = barHeights
        next.removeFirst()
        let scaled = CGFloat(max(0.08, min(1.0, newLevel))) * 22.0 + 4.0
        next.append(scaled)
        barHeights = next
    }
}

/// Non-activating NSPanel that floats cleanly above full-screen apps and Spaces
/// without stealing focus from the user's active text field.
@MainActor
public final class FloatingPillController {
    private var panel: NSPanel?
    public let model = FloatingPillModel()
    private var autoHideTask: Task<Void, Never>?

    public init() {}

    public func show(state: PillDisplayState) {
        autoHideTask?.cancel()
        model.state = state

        if case .hidden = state {
            panel?.orderOut(nil)
            return
        }

        let panel = ensurePanel()
        let targetWidth: CGFloat
        switch state {
        case .error, .notice:
            targetWidth = 320
        case .listening:
            targetWidth = 280
        default:
            targetWidth = 220
        }
        panel.setContentSize(NSSize(width: targetWidth, height: 48))
        positionBottomCenter(panel)
        panel.orderFrontRegardless()

        switch state {
        case .error:
            scheduleAutoHide(seconds: 3.5)
        case .notice:
            scheduleAutoHide(seconds: 2.5)
        default:
            break
        }
    }

    public func updateLevel(_ level: Float) {
        model.updateLevel(level)
    }

    public func hide() {
        autoHideTask?.cancel()
        model.state = .hidden
        model.level = 0
        panel?.orderOut(nil)
    }

    private func scheduleAutoHide(seconds: Double) {
        autoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let pill = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pill.isFloatingPanel = true
        pill.level = .statusBar
        pill.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        pill.isOpaque = false
        pill.backgroundColor = .clear
        pill.hasShadow = true
        pill.appearance = NSAppearance(named: .darkAqua)
        pill.ignoresMouseEvents = true
        pill.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: FloatingPillView(model: model))
        hosting.frame = pill.contentView?.bounds ?? .zero
        hosting.autoresizingMask = [.width, .height]
        pill.contentView = hosting

        self.panel = pill
        return pill
    }

    private func positionBottomCenter(_ panel: NSPanel) {
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visibleFrame = screen?.visibleFrame else { return }

        let size = panel.frame.size
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.minY + 34
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct FloatingPillView: View {
    let model: FloatingPillModel

    var body: some View {
        HStack(spacing: 10) {
            statusLeading
            statusBody
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .frame(minWidth: 160, maxWidth: 312, minHeight: 42)
        // Keeps white text readable when the glass sits over a white page.
        .background(.black.opacity(0.5), in: Capsule())
        .floatingGlass(in: Capsule()) {
            Capsule()
                .fill(Color.black.opacity(0.76))
                .overlay(Capsule().strokeBorder(borderColor, lineWidth: 1))
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var statusLeading: some View {
        switch model.state {
        case .listening(let handsFree, _):
            Circle()
                .fill(handsFree ? Color.orange : Color.pink)
                .frame(width: 8, height: 8)
        case .transcribing, .polishing, .editing:
            ProgressView()
                .controlSize(.small)
                .tint(.white)
        case .notice:
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.mint)
                .font(.system(size: 13))
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.system(size: 13))
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusBody: some View {
        switch model.state {
        case .listening(let handsFree, let stopKeyLabel):
            HStack(spacing: 3) {
                ForEach(Array(model.barHeights.enumerated()), id: \.offset) { _, h in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(handsFree ? Color.orange : Color.pink)
                        .frame(width: 3, height: h)
                        .animation(.easeOut(duration: 0.08), value: h)
                }
            }
            .frame(height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(handsFree ? "Hands-free" : "Listening")
                    .font(.system(size: 12, weight: .semibold))
                Text(handsFree ? "Press \(stopKeyLabel) to stop" : "Press Control for hands-free")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
            }
            .lineLimit(1)

        case .transcribing:
            Text("Transcribing…")
                .font(.system(size: 12, weight: .medium))

        case .polishing:
            Text("Polishing…")
                .font(.system(size: 12, weight: .medium))

        case .editing:
            Text("Editing…")
                .font(.system(size: 12, weight: .medium))

        case .notice(let msg), .error(let msg):
            Text(msg)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)

        case .hidden:
            EmptyView()
        }
    }

    private var borderColor: Color {
        switch model.state {
        case .listening(let handsFree, _):
            return (handsFree ? Color.orange : Color.pink).opacity(0.55)
        case .notice:
            return Color.mint.opacity(0.55)
        case .error:
            return Color.yellow.opacity(0.55)
        default:
            return Color.white.opacity(0.16)
        }
    }
}

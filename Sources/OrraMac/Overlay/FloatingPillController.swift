import AppKit
import SwiftUI

public enum PillDisplayState: Equatable {
    case hidden
    /// `needsProvider`: the style can't change dictation until a cleanup provider is chosen.
    case listening(handsFree: Bool, stopKeyLabel: String, style: String, needsProvider: Bool)
    case transcribing
    case polishing
    case editing
    case notice(String)
    case error(String)

    var isListening: Bool {
        if case .listening = self { true } else { false }
    }
}

@MainActor
@Observable
public final class FloatingPillModel {
    public var state: PillDisplayState = .hidden
    /// Recent microphone levels from 0 to 1, oldest first.
    public private(set) var levels = FloatingPillModel.silence
    private static let silence = [Float](repeating: 0, count: 70)

    public func updateLevel(_ newLevel: Float) {
        levels.removeFirst()
        levels.append(max(0, min(1, newLevel)))
    }

    public func clearLevels() {
        levels = Self.silence
    }
}

/// Non-activating NSPanel that floats cleanly above full-screen apps and Spaces
/// without stealing focus from the user's active text field.
@MainActor
public final class FloatingPillController {
    static let listeningSize = NSSize(width: 470, height: 108)
    private var panel: NSPanel?
    public let model = FloatingPillModel()
    private var autoHideTask: Task<Void, Never>?

    public init() {}

    public func show(state: PillDisplayState) {
        autoHideTask?.cancel()
        // Locking hands-free keeps the waveform; a new recording starts flat.
        if !model.state.isListening { model.clearLevels() }
        model.state = state

        if case .hidden = state {
            panel?.orderOut(nil)
            return
        }

        let panel = ensurePanel()
        let size: NSSize
        switch state {
        case .error, .notice:
            size = NSSize(width: 320, height: 48)
        case .listening:
            size = Self.listeningSize
        default:
            size = NSSize(width: 220, height: 48)
        }
        panel.setContentSize(size)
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

struct FloatingPillView: View {
    let model: FloatingPillModel

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: model.state.isListening ? 24 : 21, style: .continuous)
    }

    var body: some View {
        content
            // Keeps white text readable when the glass sits over a white page.
            .background(.black.opacity(0.5), in: shape)
            .floatingGlass(in: shape) {
                shape
                    .fill(Color.black.opacity(0.76))
                    .overlay(shape.strokeBorder(borderColor, lineWidth: 1))
            }
            .foregroundStyle(.white)
    }

    @ViewBuilder
    private var content: some View {
        if case .listening(let handsFree, let stopKeyLabel, let style, let needsProvider) = model.state {
            ListeningCard(levels: model.levels, handsFree: handsFree, stopKeyLabel: stopKeyLabel, style: style, needsProvider: needsProvider)
        } else {
            HStack(spacing: 10) {
                statusLeading
                statusBody
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .frame(minWidth: 160, maxWidth: 312, minHeight: 42)
        }
    }

    @ViewBuilder
    private var statusLeading: some View {
        switch model.state {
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
        case .listening, .hidden:
            EmptyView()
        }
    }

    @ViewBuilder
    private var statusBody: some View {
        switch model.state {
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

        case .listening, .hidden:
            EmptyView()
        }
    }

    private var borderColor: Color {
        switch model.state {
        case .listening(let handsFree, _, _, _):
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

/// Waveform on top; writing style and the keys that work right now below.
private struct ListeningCard: View {
    let levels: [Float]
    let handsFree: Bool
    let stopKeyLabel: String
    let style: String
    let needsProvider: Bool

    var body: some View {
        VStack(spacing: 10) {
            Canvas { context, size in
                let step = size.width / CGFloat(levels.count)
                for (index, level) in levels.enumerated() {
                    // The square root keeps quiet speech visible.
                    let height = 3 + CGFloat(level.squareRoot()) * (size.height - 3)
                    let bar = CGRect(x: CGFloat(index) * step + 1, y: (size.height - height) / 2, width: step - 2, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.white.opacity(level < 0.01 ? 0.35 : 0.9)))
                }
            }
            .frame(height: 44)
            .accessibilityHidden(true)

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(handsFree ? Color.orange : Color.pink)
                        .frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(style)
                        if needsProvider {
                            Text("Needs AI provider")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.82))
                        }
                    }
                }
                Spacer(minLength: 0)
                Group {
                    if !handsFree { KeyHint(action: "Hands-free", key: "⌃") }
                    KeyHint(action: handsFree ? "Stop" : "Release", key: stopKeyLabel)
                    KeyHint(action: "Cancel", key: "esc")
                }
                .fixedSize()
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

private struct KeyHint: View {
    let action: String
    let key: String

    var body: some View {
        HStack(spacing: 5) {
            Text(action).foregroundStyle(.white.opacity(0.82))
            Text(key)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 18)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
        }
    }
}

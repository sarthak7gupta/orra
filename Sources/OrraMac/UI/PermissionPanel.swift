import AppKit
import SwiftUI

/// A nonactivating file drag source keeps System Settings in front during setup.
@MainActor
final class PermissionPanel {
    private var panel: NSPanel?

    func show(title: String) {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return }
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 268, height: 178),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = NSHostingView(rootView: PermissionCard(app: app, title: title))
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: frame.minX + 20, y: frame.midY + window.frame.height / 2))
        }
        panel = window
        window.orderFrontRegardless()
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct PermissionCard: View {
    let app: URL
    let title: String

    var body: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityLabel("Orra application")
                .onDrag { NSItemProvider(object: app as NSURL) }
            Text("Drag Orra into \(title)")
                .font(.headline)
            Text("If Orra is already listed, turn it on. Otherwise, drag the icon above or use the + button.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(14)
        .frame(width: 268)
    }
}

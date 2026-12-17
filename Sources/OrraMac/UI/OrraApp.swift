import AppKit
import OrraCore
import SwiftUI

@MainActor
private final class OrraAppDelegate: NSObject, NSApplicationDelegate {
    var openWindow: OpenWindowAction?
    var onDashboardClosed: (() -> Void)?
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            MainActor.assumeIsolated {
                self?.handleWindowWillClose(window)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openWindow else { return true }
        showSettings(using: openWindow)
        return false
    }

    func showSettings(using openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeSettings(using dismissWindow: DismissWindowAction) {
        if let window = dashboardWindow() {
            window.performClose(nil)
        } else {
            dismissWindow(id: "dashboard")
            returnToMenuBarOnly()
        }
    }

    private func handleWindowWillClose(_ window: NSWindow) {
        guard isDashboardWindow(window) else { return }
        onDashboardClosed?()
        // Wait one run-loop turn so AppKit finishes closing the window before switching policy.
        DispatchQueue.main.async { [weak self] in
            self?.returnToMenuBarOnly()
        }
    }

    private func returnToMenuBarOnly() {
        let hasVisibleSettings = NSApp.windows.contains { isDashboardWindow($0) && $0.isVisible }
        guard !hasVisibleSettings else { return }
        if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
        NSApp.deactivate()
    }

    private func dashboardWindow() -> NSWindow? {
        NSApp.windows.first { isDashboardWindow($0) }
    }

    private func isDashboardWindow(_ window: NSWindow) -> Bool {
        if let id = window.identifier?.rawValue, id.contains("dashboard") {
            return true
        }
        return window.title == "Orra Settings"
    }
}

@main
struct OrraApp: App {
    @NSApplicationDelegateAdaptor(OrraAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var controller = AppController()

    var body: some Scene {
        Window("Orra Settings", id: "dashboard") {
            DashboardView(controller: controller)
                .frame(minWidth: 740, minHeight: 500)
                .onAppear {
                    delegate.openWindow = openWindow
                    delegate.onDashboardClosed = { [controller] in
                        controller.permissionPanel.dismiss()
                    }
                    if NSApp.activationPolicy() != .regular {
                        NSApp.setActivationPolicy(.regular)
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 820, height: 560)
        .commands {
            CommandGroup(after: .saveItem) {
                Button("Close Settings") {
                    delegate.closeSettings(using: dismissWindow)
                }
                .keyboardShortcut("w", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContent(controller: controller, onOpenSettings: {
                delegate.showSettings(using: openWindow)
            })
        } label: {
            Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform")
        }
    }
}

private struct MenuBarContent: View {
    @Bindable var controller: AppController
    let onOpenSettings: () -> Void

    var body: some View {
        Text("Orra — \(controller.statusText)")
            .font(.headline)

        ForEach(controller.setupIssues, id: \.self) { issue in
            Text(issue)
        }

        if let error = controller.lastError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Divider()

        Button(controller.isRecording ? "Stop Dictation" : "Start Dictation") {
            controller.toggleManualRecording()
        }

        if controller.isRecording || controller.isProcessing {
            Button("Cancel") {
                controller.cancelEverything()
            }
        }

        Menu("Style: \(controller.settings.style.displayName)") {
            ForEach(DictationStyle.allCases) { style in
                Button {
                    controller.settings.style = style
                    controller.persistSettings()
                } label: {
                    if controller.settings.style == style {
                        Label(style.displayName, systemImage: "checkmark")
                    } else {
                        Text(style.displayName)
                    }
                }
            }
        }

        Divider()

        Button("Open Settings") {
            onOpenSettings()
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Quit Orra") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

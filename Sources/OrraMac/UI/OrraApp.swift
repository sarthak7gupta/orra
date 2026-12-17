import AppKit
import OrraCore
import SwiftUI

@MainActor
private final class OrraAppDelegate: NSObject, NSApplicationDelegate {
    var openWindow: OpenWindowAction?
    var onDashboardClosed: (() -> Void)?
    var controller: AppController?
    private var closeObserver: NSObjectProtocol?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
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

    func applicationWillTerminate(_ notification: Notification) {
        LlamaServerClient.shutdownSync()
    }

    func updateStatusIcon(isRecording: Bool) {
        let symbol = isRecording ? "waveform.circle.fill" : "waveform"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Orra")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Orra")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showContextMenu(from: sender)
        } else {
            if let openWindow {
                showSettings(using: openWindow)
            } else {
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        if let controller {
            let status = NSMenuItem(title: "Orra — \(controller.statusText)", action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
            menu.addItem(.separator())

            let toggleTitle = controller.isRecording ? "Stop Dictation" : "Start Dictation"
            let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleDictationAction), keyEquivalent: "")
            toggleItem.target = self
            menu.addItem(toggleItem)

            if controller.isRecording || controller.isProcessing {
                let cancelItem = NSMenuItem(title: "Cancel", action: #selector(cancelDictationAction), keyEquivalent: "")
                cancelItem.target = self
                menu.addItem(cancelItem)
            }
            menu.addItem(.separator())
        }

        let openItem = NSMenuItem(title: "Open Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let quitItem = NSMenuItem(title: "Quit Orra", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func toggleDictationAction() {
        controller?.toggleManualRecording()
    }

    @objc private func cancelDictationAction() {
        controller?.cancelEverything()
    }

    @objc private func openSettingsAction() {
        if let openWindow {
            showSettings(using: openWindow)
        }
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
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
                    delegate.controller = controller
                    delegate.openWindow = openWindow
                    delegate.onDashboardClosed = { [controller] in
                        controller.permissionPanel.dismiss()
                    }
                    delegate.updateStatusIcon(isRecording: controller.isRecording)
                    if NSApp.activationPolicy() != .regular {
                        NSApp.setActivationPolicy(.regular)
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onChange(of: controller.isRecording) { _, recording in
                    delegate.updateStatusIcon(isRecording: recording)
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
    }
}

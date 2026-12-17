import AppKit
import OrraCore
import SwiftUI

@MainActor
private final class OrraAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let controller = AppController()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Launch silently in the menu bar only (never pop Settings on Spotlight/Login launch).
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        observeRecordingState()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        LlamaServerClient.shutdownSync()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func observeRecordingState() {
        withObservationTracking {
            let recording = controller.isRecording
            updateStatusIcon(isRecording: recording)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeRecordingState()
            }
        }
    }

    private func updateStatusIcon(isRecording: Bool) {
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
            showSettings()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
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
        controller.toggleManualRecording()
    }

    @objc private func cancelDictationAction() {
        controller.cancelEverything()
    }

    @objc private func openSettingsAction() {
        showSettings()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    func showSettings() {
        let window = ensureSettingsWindow()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func ensureSettingsWindow() -> NSWindow {
        if let existing = settingsWindow {
            return existing
        }
        let hosting = NSHostingController(
            rootView: DashboardView(controller: controller)
                .frame(minWidth: 740, minHeight: 500)
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Orra Settings"
        window.identifier = NSUserInterfaceItemIdentifier("orra.dashboard")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 820, height: 560))
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.settingsWindow = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === settingsWindow else { return }
        controller.permissionPanel.dismiss()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settingsWindow?.isVisible != true else { return }
            if NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
            NSApp.deactivate()
        }
    }
}

@main
struct OrraApp: App {
    @NSApplicationDelegateAdaptor(OrraAppDelegate.self) private var delegate

    var body: some Scene {
        // Keep Settings scene only so SwiftUI's App lifecycle stays alive without auto-opening a window on launch.
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(after: .saveItem) {
                Button("Close Settings") {
                    NSApp.keyWindow?.performClose(nil)
                }
                .keyboardShortcut("w", modifiers: .command)
            }
        }
    }
}

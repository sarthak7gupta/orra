import AppKit
import OrraCore
import SwiftUI

@main
@MainActor
final class OrraAppMain {
    static let delegate = OrraAppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class OrraAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let controller = AppController()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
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

    /// Standard App, File, Edit and Window menus so ⌘W, ⌘C, ⌘V, ⌘A, ⌘M work inside Settings.
    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Orra")
        appMenu.addItem(withTitle: "About Orra", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettingsAction), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Orra", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Orra", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    private func observeRecordingState() {
        withObservationTracking {
            updateStatusIcon(isRecording: controller.isRecording, isPaused: controller.settings.paused)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeRecordingState()
            }
        }
    }

    private func updateStatusIcon(isRecording: Bool, isPaused: Bool) {
        let symbol = isPaused ? "pause.circle" : isRecording ? "waveform.circle.fill" : "waveform"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: isPaused ? "Orra, paused" : "Orra")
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
        // Otherwise AppKit re-enables every item that has a target.
        menu.autoenablesItems = false
        let status = NSMenuItem(title: "Orra — \(controller.statusText)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let toggleTitle = controller.isRecording ? "Stop Dictation" : "Start Dictation"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleDictationAction), keyEquivalent: "")
        toggleItem.target = self
        toggleItem.isEnabled = !controller.settings.paused
        menu.addItem(toggleItem)

        if controller.isRecording || controller.isProcessing {
            let cancelItem = NSMenuItem(title: "Cancel", action: #selector(cancelDictationAction), keyEquivalent: "")
            cancelItem.target = self
            menu.addItem(cancelItem)
        }
        let editItem = NSMenuItem(title: "Edit Selected Text…", action: #selector(editSelectionAction), keyEquivalent: "e")
        editItem.keyEquivalentModifierMask = [.control, .option]
        editItem.target = self
        editItem.isEnabled = !controller.settings.paused && controller.settings.editEnabled
        menu.addItem(editItem)
        menu.addItem(.separator())
        addPauseItems(to: menu)
        menu.addItem(.separator())

        let dictationItem = NSMenuItem(title: "Voice Dictation", action: #selector(toggleDictationEnabledAction), keyEquivalent: "")
        dictationItem.target = self
        dictationItem.state = controller.settings.dictationEnabled ? .on : .off
        menu.addItem(dictationItem)

        let autocompleteItem = NSMenuItem(title: "Text Completion (Tab)", action: #selector(toggleAutocompleteEnabledAction), keyEquivalent: "")
        autocompleteItem.target = self
        autocompleteItem.state = controller.settings.autocomplete.enabled ? .on : .off
        menu.addItem(autocompleteItem)

        let visualItem = NSMenuItem(title: "Visual Context (Screen)", action: #selector(toggleVisualContextAction), keyEquivalent: "")
        visualItem.target = self
        visualItem.indentationLevel = 1
        visualItem.state = controller.settings.autocomplete.visualContextEnabled ? .on : .off
        // Only an on-device model receives screen text.
        visualItem.isEnabled = controller.settings.autocomplete.enabled && controller.settings.autocomplete.usesLocalBaseModel
        menu.addItem(visualItem)

        let autocorrectItem = NSMenuItem(title: "Local Auto-Correct", action: #selector(toggleAutocorrectEnabledAction), keyEquivalent: "")
        autocorrectItem.target = self
        autocorrectItem.state = controller.settings.autocorrect.enabled ? .on : .off
        menu.addItem(autocorrectItem)

        let localOnlyItem = NSMenuItem(title: "Local Only", action: #selector(toggleLocalOnlyAction), keyEquivalent: "")
        localOnlyItem.target = self
        localOnlyItem.state = controller.settings.localOnly ? .on : .off
        menu.addItem(localOnlyItem)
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

    @objc private func editSelectionAction() {
        // Let this menu close before the next one opens.
        DispatchQueue.main.async { [controller] in controller.showEditMenu() }
    }

    private func addPauseItems(to menu: NSMenu) {
        if controller.settings.paused {
            let resume = NSMenuItem(title: "Resume Orra", action: #selector(togglePausedAction), keyEquivalent: "")
            resume.target = self
            menu.addItem(resume)
            return
        }
        let everywhere = pauseMenu("Pause Orra", app: nil)
        let indefinite = NSMenuItem(title: "Until I Resume", action: #selector(togglePausedAction), keyEquivalent: "")
        indefinite.target = self
        everywhere.submenu?.addItem(.separator())
        everywhere.submenu?.addItem(indefinite)
        menu.addItem(everywhere)

        // The status menu doesn't activate Orra, so this is still the app the user was in.
        let front = NSWorkspace.shared.frontmostApplication
        let current = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.bundleIdentifier
        if controller.settings.pauseEnd(in: current) == nil {
            let item = pauseMenu("Pause in \(current == nil ? "Current App" : front?.localizedName ?? "Current App")", app: current)
            item.isEnabled = current != nil
            menu.addItem(item)
        }
        for app in controller.settings.appPauses.keys.sorted() {
            guard let end = controller.settings.pauseEnd(in: app) else { continue }
            let name = InstalledApps.name(for: app) ?? app
            let resume = NSMenuItem(title: "Resume in \(name) (paused until \(AppController.time(end)))",
                                    action: #selector(resumeAppAction(_:)), keyEquivalent: "")
            resume.target = self
            resume.representedObject = app
            menu.addItem(resume)
        }
    }

    private func pauseMenu(_ title: String, app: String?) -> NSMenuItem {
        let submenu = NSMenu()
        for length in PauseLength.allCases {
            let item = NSMenuItem(title: length.title, action: #selector(pauseAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = length.rawValue
            item.representedObject = app
            submenu.addItem(item)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @objc private func pauseAction(_ sender: NSMenuItem) {
        guard let end = PauseLength(rawValue: sender.tag)?.end() else { return }
        if let app = sender.representedObject as? String {
            controller.pause(app: app, until: end)
        } else {
            controller.setPaused(true, until: end)
        }
    }

    @objc private func resumeAppAction(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? String else { return }
        controller.pause(app: app, until: nil)
    }

    @objc private func togglePausedAction() {
        controller.setPaused(!controller.settings.paused)
    }

    @objc private func toggleLocalOnlyAction() {
        controller.setLocalOnly(!controller.settings.localOnly)
    }

    @objc private func toggleDictationEnabledAction() {
        controller.settings.dictationEnabled.toggle()
        controller.persistSettings()
    }

    @objc private func toggleAutocompleteEnabledAction() {
        controller.settings.autocomplete.enabled.toggle()
        controller.persistSettings()
    }

    @objc private func toggleVisualContextAction() {
        controller.setVisualContext(!controller.settings.autocomplete.visualContextEnabled)
    }

    @objc private func toggleAutocorrectEnabledAction() {
        controller.settings.autocorrect.enabled.toggle()
        controller.persistSettings()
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
                .frame(minWidth: 820, minHeight: 560)
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Orra Settings"
        window.identifier = NSUserInterfaceItemIdentifier("orra.dashboard")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 980, height: 720))
        window.center()
        window.setFrameAutosaveName("OrraSettings")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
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

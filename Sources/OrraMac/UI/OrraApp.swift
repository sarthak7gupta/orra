import AppKit
import OrraCore
import SwiftUI

@MainActor
private final class OrraAppDelegate: NSObject, NSApplicationDelegate {
    var openWindow: OpenWindowAction?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let openWindow else { return true }
        openWindow(id: "dashboard")
        sender.activate()
        return false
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
                    // Keep the scene action available after the Settings window closes.
                    delegate.openWindow = openWindow
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                }
                .onDisappear {
                    controller.permissionPanel.dismiss()
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .defaultSize(width: 820, height: 560)
        .commands {
            CommandGroup(after: .saveItem) {
                Button("Close Settings") {
                    dismissWindow(id: "dashboard")
                }
                .keyboardShortcut("w", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuBarContent(controller: controller)
        } label: {
            Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform")
        }
    }
}

private struct MenuBarContent: View {
    @Bindable var controller: AppController
    @Environment(\.openWindow) private var openWindow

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
            openWindow(id: "dashboard")
            NSApp.activate()
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Quit Orra") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

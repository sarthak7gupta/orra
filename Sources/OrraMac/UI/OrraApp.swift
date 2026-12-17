import AppKit
import OrraCore
import SwiftUI

@main
struct OrraApp: App {
    @State private var controller = AppController()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(controller: controller)
        } label: {
            Image(systemName: controller.isRecording ? "waveform.circle.fill" : "waveform")
        }

        Window("Orra", id: "dashboard") {
            DashboardView(controller: controller)
                .frame(minWidth: 740, minHeight: 500)
        }
        .defaultSize(width: 820, height: 560)
    }
}

private struct MenuBarContent: View {
    @Bindable var controller: AppController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Orra — \(controller.statusText)")
            .font(.headline)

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

        Button("Open Orra…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "dashboard")
        }
        .keyboardShortcut(",", modifiers: .command)

        Button("Quit Orra") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}

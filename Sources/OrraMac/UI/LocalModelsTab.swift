import SwiftUI
import OrraCore

struct LocalTextPicker: View {
    @Bindable var controller: AppController
    @Binding var selection: String

    var body: some View {
        Picker("Local model", selection: $selection) {
            ForEach(ManagedModel.text) { model in
                Text(model.title).tag(model.id)
            }
        }
        .onChange(of: selection) { _, _ in controller.persistSettings() }
        if !controller.downloadedModels.contains(where: { $0.id == selection }) {
            Text("Install this model in Local Models before use.").foregroundStyle(.orange)
        }
    }
}

struct LocalModelsTab: View {
    @Bindable var controller: AppController
    @State private var deletion: ManagedModel?

    var body: some View {
        Form {
            Section {
                Text("The first install also downloads a shared engine. Orra removes it when you delete the last model that uses it.")
                Text("Models come from Hugging Face and engines from Orra releases on GitHub. Each model has its own terms. External installations are left alone.")
                    .foregroundStyle(.secondary)
            }
            Section("Speech recognition") {
                ForEach(ManagedModel.speech) { row($0) }
            }
            Section("Text cleanup, commands and autocomplete") {
                ForEach(ManagedModel.text) { row($0) }
                Text("Choosing a completion model does not enable autocomplete. Turn it on in Autocomplete when ready.")
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Local Models")
        .onAppear { controller.refreshDownloadedModels() }
        .confirmationDialog("Delete \(deletion?.title ?? "model")?",
                            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                            titleVisibility: .visible, presenting: deletion) { model in
            Button("Delete model", role: .destructive) { controller.deleteModel(model) }
        } message: { _ in
            Text("If selected, speech will switch to Apple Speech. Cleanup and autocomplete using this model will turn off. You can install it again later.")
        }
    }

    private func row(_ model: ManagedModel) -> some View {
        let installed = controller.downloadedModels.contains(model)
        let ready = controller.modelManager.hasEngine(model)
        let busy = controller.modelDownloadProgress.keys.contains { $0.engine == model.engine }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.title).fontWeight(.medium)
                Spacer()
                if installed && ready { Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.green) }
            }
            HStack {
                Link("Model card ↗", destination: URL(string: "https://huggingface.co/\(model.repository)")!)
                Spacer()
                if let progress = controller.modelDownloadProgress[model] {
                    if progress == 0 { Text("Checking…") }
                    else if progress >= 0.99 { Text("Verifying…") }
                    ProgressView(value: progress).frame(width: 90)
                    Button("Cancel") { controller.cancelInstall(model) }
                } else {
                    if installed && ready { selectionMenu(model) }
                    Button(installed ? (ready ? "Update" : "Install engine") : "Install") { controller.installModel(model) }
                        .disabled(busy)
                    if installed {
                        Button("Delete", role: .destructive) { deletion = model }
                            .disabled(busy || controller.isRecording || controller.isProcessing)
                    }
                }
            }
            .controlSize(.small)
            if !ready, let size = controller.modelManager.engineSize(model) {
                Text("Includes an additional \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) for \(model.engine).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = controller.modelMessages[model] {
                Text(message).font(.caption).textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func selectionMenu(_ model: ManagedModel) -> some View {
        if ManagedModel.speech.contains(model) {
            let kind: STTProviderKind = model == .parakeet ? .parakeet : .localWhisper
            let active = controller.settings.sttProvider == kind && controller.settings.sttModel == model.id
            Button(active ? "Selected" : "Use for speech") {
                controller.settings.sttProvider = kind
                controller.settings.sttModel = model.id
                controller.persistSettings()
            }.disabled(active)
        } else {
            let cleanup = controller.settings.llmProvider == .managed && controller.settings.llmModel == model.id
            let completion = controller.settings.autocomplete.provider == .managed && controller.settings.autocomplete.model == model.id
            Menu("Use for…") {
                Button(cleanup ? "✓ Cleanup & commands" : "Cleanup & commands") {
                    controller.settings.llmProvider = .managed
                    controller.settings.llmModel = model.id
                    controller.persistSettings()
                }
                Button(completion ? "✓ Autocomplete" : "Autocomplete") {
                    controller.settings.autocomplete.provider = .managed
                    controller.settings.autocomplete.model = model.id
                    controller.persistSettings()
                }
            }.fixedSize()
        }
    }
}

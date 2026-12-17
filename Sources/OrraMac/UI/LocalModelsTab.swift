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
        let settings = controller.settings
        let speech = settings.sttProvider == (model == .parakeet ? .parakeet : .localWhisper)
            && settings.sttModel == model.id
        let cleanup = settings.llmProvider == .managed && settings.llmModel == model.id
        let completion = settings.autocomplete.provider == .managed && settings.autocomplete.model == model.id
        let selected = speech || cleanup || completion
        let busy = controller.modelDownloadProgress.keys.contains { $0.engine == model.engine }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.title).fontWeight(.medium)
                Spacer()
                if selected {
                    Label("Selected", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .fixedSize()
                } else if installed && ready {
                    Label("Installed", systemImage: "checkmark.circle").foregroundStyle(.green)
                }
            }
            if cleanup || completion {
                let roles = [cleanup ? "Cleanup & commands" : nil,
                             completion ? (settings.autocomplete.enabled ? "Autocomplete" : "Autocomplete (off)") : nil]
                Text(roles.compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if selected && !installed && controller.modelDownloadProgress[model] == nil {
                Text("Install this model before use.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Link("Model card ↗", destination: URL(string: "https://huggingface.co/\(model.repository)")!)
                Spacer()
                let alreadySelected = speech || (model.isBaseCompletionModel ? completion : (cleanup && completion))
                Group {
                    if ManagedModel.speech.contains(model) {
                        Button("Use") {
                            controller.settings.sttProvider = model == .parakeet ? .parakeet : .localWhisper
                            controller.settings.sttModel = model.id
                            controller.persistSettings()
                        }
                    } else {
                        textModelMenu(model, cleanup: cleanup, completion: completion)
                    }
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(!installed || !ready || alreadySelected || controller.modelDownloadProgress[model] != nil)
                .help(!installed || !ready ? "Finish installing this model and its engine first." :
                      alreadySelected ? "Already selected" : "Use this model")
                if let progress = controller.modelDownloadProgress[model] {
                    switch progress {
                    case .checking:
                        ProgressView().controlSize(.small)
                        Text("Checking…")
                    case let .downloading(received, total):
                        let fraction = Double(received) / Double(total)
                        Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                        ProgressView(value: fraction).frame(width: 90)
                    case .verifying, .finished:
                        ProgressView().controlSize(.small)
                        Text("Verifying…")
                    }
                    Button("Cancel") { controller.cancelInstall(model) }
                } else {
                    Button(installed ? (ready ? "Update" : "Install engine") : "Install") { controller.installModel(model) }
                        .disabled(busy)
                    if installed {
                        Button("Delete", role: .destructive) { deletion = model }
                            .disabled(busy || controller.isRecording || controller.isProcessing)
                    }
                }
            }
            .controlSize(.small)
            if case let .downloading(received, total) = controller.modelDownloadProgress[model] {
                Text("Downloading \(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else if !ready, let size = controller.modelManager.engineSize(model) {
                Text("Includes an additional \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) for \(model.engine).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = controller.modelMessages[model] {
                Text(message).font(.caption).textSelection(.enabled)
            }
        }
        .padding(.vertical, 4)
    }

    private func textModelMenu(_ model: ManagedModel, cleanup: Bool, completion: Bool) -> some View {
        Group {
            if model.isBaseCompletionModel {
                Button("Use for Autocomplete") {
                    controller.settings.autocomplete.provider = .managed
                    controller.settings.autocomplete.model = model.id
                    controller.persistSettings()
                }
                .disabled(completion)
            } else {
                Menu("Use") {
                    Button("Cleanup & commands") {
                        controller.settings.llmProvider = .managed
                        controller.settings.llmModel = model.id
                        controller.persistSettings()
                    }
                    .disabled(cleanup)
                    Button("Autocomplete") {
                        controller.settings.autocomplete.provider = .managed
                        controller.settings.autocomplete.model = model.id
                        controller.persistSettings()
                    }
                    .disabled(completion)
                }
            }
        }
        .fixedSize()
    }
}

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
            CustomModelOptions(models: controller.settings.customModels.filter { !$0.speech })
        }
        .onChange(of: selection) { _, _ in controller.persistSettings() }
        AddModelButton(controller: controller, speech: false) { selection = $0.id }
        if !controller.downloadedModels.contains(where: { $0.id == selection }) {
            Text(selection.hasPrefix("/") ? "This file was moved or deleted. Choose it again." : "Install this model in Local Models before use.")
                .foregroundStyle(.orange)
        }
    }
}

/// The user's own files, as extra choices in a model picker.
struct CustomModelOptions: View {
    let models: [CustomModel]

    var body: some View {
        if !models.isEmpty {
            Divider()
            ForEach(models) { Text("\($0.name) · Custom").tag($0.id) }
        }
    }
}

/// Lists model files other apps already downloaded, or opens any file.
struct AddModelButton: View {
    let controller: AppController
    /// Limits the choice to speech or text models. Nil accepts both.
    var speech: Bool?
    var added: (CustomModel) -> Void = { _ in }
    @State private var found: [FoundModel] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu("Use a Model You Have…", systemImage: "externaldrive") {
                Section(found.isEmpty ? "No models from other apps found" : "Found on this Mac") {
                    ForEach(found) { model in
                        Button("\(model.name) (\(model.source))") { add(model.url) }
                    }
                }
                Button("Choose File…", action: choose)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .fixedSize()
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
        }
        .task {
            let all = await Task.detached { FoundModel.all() }.value
            found = all.filter { speech == nil || ($0.url.pathExtension == "bin") == speech }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = "Choose a GGUF text model or a whisper.cpp speech model. Orra uses the file where it is."
        panel.showsHiddenFiles = true // Ollama and LM Studio keep models in hidden folders.
        panel.resolvesAliases = false // Hugging Face links have readable names, the files behind them don't.
        panel.prompt = "Use"
        if panel.runModal() == .OK, let url = panel.url { add(url) }
    }

    private func add(_ url: URL) {
        problem = nil
        do {
            let name = found.first { $0.url.path == url.path }?.name
            if let speech, try CustomModel(file: url).speech != speech {
                problem = speech ? "That is a text model. Choose it under AI Cleanup or Autocomplete." : "That is a speech model. Choose it under Speech-to-Text."
                return
            }
            added(try controller.addModel(url, name: name))
        } catch {
            problem = error.localizedDescription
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
            SearchableSection("Speech recognition") {
                ForEach(ManagedModel.speech) { row($0) }
            }
            SearchableSection("Text cleanup, commands and autocomplete") {
                ForEach(ManagedModel.text) { row($0) }
                Text("Choosing a completion model does not enable autocomplete. Turn it on in Autocomplete when ready.")
                    .font(.caption)
            }
            SearchableSection("Your own models") {
                Text("Use a model that Ollama, LM Studio or another app already downloaded. Orra reads the file where it is and never changes or deletes it. If that app removes it, choose another model here.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(controller.settings.customModels) { row($0.managed, name: $0.name) }
                AddModelButton(controller: controller)
            }
        }
        .formStyle(.grouped)
        .onAppear { controller.refreshDownloadedModels() }
        .confirmationDialog("\(deletion?.isCustom == true ? "Remove" : "Delete") \(deletion?.title ?? "model")?",
                            isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                            titleVisibility: .visible, presenting: deletion) { model in
            Button(model.isCustom ? "Remove from Orra" : "Delete model", role: .destructive) { controller.deleteModel(model) }
        } message: { model in
            Text("If selected, speech will switch to Apple Speech. Cleanup and autocomplete using this model will turn off. "
                 + (model.isCustom ? "The file itself stays where it is." : "You can install it again later."))
        }
    }

    private func row(_ model: ManagedModel, name: String? = nil) -> some View {
        let installed = controller.downloadedModels.contains(model)
        let ready = controller.modelManager.hasEngine(model)
        let settings = controller.settings
        let speechProvider: STTProviderKind = switch model {
        case .parakeet: .parakeet
        case .tinyasr: .tinyasr
        default: .localWhisper
        }
        let speech = settings.sttProvider == speechProvider
            && settings.sttModel == model.id
        let cleanup = settings.llmProvider == .managed && settings.llmModel == model.id
        let completion = settings.autocomplete.provider == .managed && settings.autocomplete.model == model.id
        let selected = speech || cleanup || completion
        let busy = controller.modelDownloadProgress.keys.contains { $0.engine == model.engine }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name.map { "\($0) · Custom" } ?? model.title).fontWeight(.medium)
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
                Text(model.isCustom ? "This file was moved or deleted." : "Install this model before use.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if model.isCustom {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: model.id)])
                    }
                    .disabled(!installed)
                    .help(model.id)
                } else {
                    Link("Model card ↗", destination: URL(string: "https://huggingface.co/\(model.repository)")!)
                }
                Spacer()
                let alreadySelected = speech || (model.isBaseCompletionModel ? completion : (cleanup && completion))
                Group {
                    if model.isSpeech {
                        Button("Use") {
                            controller.settings.sttProvider = speechProvider
                            controller.settings.sttModel = model.id
                            controller.persistSettings()
                        }
                    } else {
                        textModelMenu(model, cleanup: cleanup, completion: completion)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orra)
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
                    if !model.isCustom || !ready {
                        Button(installed || model.isCustom ? (ready ? "Update" : "Install engine") : "Install") { controller.installModel(model) }
                            .disabled(busy)
                    }
                    if installed || model.isCustom {
                        Button(model.isCustom ? "Remove" : "Delete", role: .destructive) { deletion = model }
                            .disabled(busy || controller.isRecording || controller.isProcessing)
                    }
                }
            }
            .controlSize(.small)
            if case let .downloading(received, total) = controller.modelDownloadProgress[model] {
                Text("Downloading \(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else if !ready, let size = controller.modelManager.engineSize(model) {
                Text("Includes an additional \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) for local inference.")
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
                        controller.settings.cleanupUsesAutocompleteModel = false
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

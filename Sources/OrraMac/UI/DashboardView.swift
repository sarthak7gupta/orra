import AppKit
import AVFoundation
import OrraCore
import SwiftUI

private enum DashboardTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case history = "History"
    case styles = "Styles"
    case dictionary = "Dictionary & Snippets"
    case providers = "Providers & Mic"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "waveform"
        case .history: return "clock"
        case .styles: return "textformat"
        case .dictionary: return "book.closed"
        case .providers: return "slider.horizontal.3"
        }
    }
}

struct DashboardView: View {
    @Bindable var controller: AppController
    @State private var selectedTab: DashboardTab = .home

    var body: some View {
        NavigationSplitView {
            List(DashboardTab.allCases, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.icon)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            Group {
                switch selectedTab {
                case .home:
                    HomeTab(controller: controller)
                case .history:
                    HistoryTab(controller: controller)
                case .styles:
                    StylesTab(controller: controller)
                case .dictionary:
                    DictionarySnippetsTab(controller: controller)
                case .providers:
                    ProvidersMicTab(controller: controller)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - Home

private struct HomeTab: View {
    @Bindable var controller: AppController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Orra")
                            .font(.largeTitle.bold())
                        Text("Hold \(controller.triggerKey.displayName) to talk · Double-tap for hands-free · Esc to cancel")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(controller.isRecording ? "Stop" : "Test Dictation") {
                        controller.toggleManualRecording()
                    }
                    .buttonStyle(.borderedProminent)
                }

                // Stats grid
                HStack(spacing: 12) {
                    StatCard(title: "Words (7d)", value: "\(controller.wordsThisWeek)")
                    StatCard(title: "Avg WPM", value: "\(controller.averageWPM)")
                    StatCard(title: "Time Saved", value: "\(controller.estimatedMinutesSaved) min")
                    StatCard(title: "Dictations", value: "\(controller.history.count)")
                }

                // Permissions checklist
                GroupBox("macOS Permissions") {
                    VStack(alignment: .leading, spacing: 10) {
                        PermissionRow(
                            title: "Microphone",
                            granted: controller.microphoneStatus == .authorized,
                            actionTitle: "Grant"
                        ) {
                            controller.requestMicrophoneAccess()
                        }
                        Divider()
                        PermissionRow(
                            title: "Accessibility & Input Monitoring",
                            granted: controller.accessibilityGranted && controller.hotkeyActive,
                            actionTitle: "Open Prompt"
                        ) {
                            controller.promptAccessibilityAccess()
                        }
                    }
                    .padding(6)
                }

                if let error = controller.lastError {
                    GroupBox("Last Error") {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(4)
                    }
                }
            }
            .padding(24)
        }
        .onAppear {
            controller.refreshPermissions()
        }
    }
}

private struct StatCard: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            Spacer()
            if granted {
                Text("Enabled")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button(actionTitle, action: action)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - History

private struct HistoryTab: View {
    @Bindable var controller: AppController
    @State private var searchText = ""

    private var filtered: [HistoryEntry] {
        guard !searchText.isEmpty else { return controller.history }
        return controller.history.filter {
            $0.finalText.localizedCaseInsensitiveContains(searchText) ||
            $0.rawText.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search history…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                Button("Clear All", role: .destructive) {
                    controller.clearHistory()
                }
                .disabled(controller.history.isEmpty)
            }
            .padding(16)

            Divider()

            if filtered.isEmpty {
                ContentUnavailableView("No Dictations Yet", systemImage: "waveform", description: Text("Hold \(controller.triggerKey.displayName) anywhere to dictate."))
            } else {
                List(filtered) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.wasCommandMode ? "Command Mode" : entry.style.displayName)
                                .font(.caption.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                            Text(entry.timestamp, style: .relative)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.finalText, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("Copy")
                        }
                        Text(entry.finalText)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }
}

// MARK: - Styles

private struct StylesTab: View {
    @Bindable var controller: AppController

    var body: some View {
        Form {
            Section("Active Style") {
                Picker("Style", selection: $controller.settings.style) {
                    ForEach(DictationStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .onChange(of: controller.settings.style) { _, _ in controller.persistSettings() }

                if controller.settings.style == .custom {
                    TextField("Custom instruction", text: $controller.settings.customStylePrompt, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: controller.settings.customStylePrompt) { _, _ in controller.persistSettings() }
                } else {
                    Text(controller.settings.style.systemInstruction)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Command Mode") {
                TextField("Wake phrase (e.g. Hey Orra)", text: $controller.settings.wakePhrase)
                    .onChange(of: controller.settings.wakePhrase) { _, _ in controller.persistSettings() }
                Text("Select text in any app, hold your talk key, and say \"\(controller.settings.wakePhrase), make this shorter\".")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Language") {
                TextField("ISO code (leave empty for Auto-detect, e.g. en, es, fr)", text: $controller.settings.language)
                    .onChange(of: controller.settings.language) { _, _ in controller.persistSettings() }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}

// MARK: - Dictionary & Snippets

private struct DictionarySnippetsTab: View {
    @Bindable var controller: AppController
    @State private var newSpoken = ""
    @State private var newReplacement = ""
    @State private var newTrigger = ""
    @State private var newExpansion = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox("Dictionary (Custom Spellings)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Spoken (e.g. aura)", text: $newSpoken)
                            TextField("Replacement (e.g. Orra)", text: $newReplacement)
                            Button("Add") {
                                guard !newSpoken.isEmpty, !newReplacement.isEmpty else { return }
                                controller.settings.dictionary.append(
                                    DictionaryEntry(spoken: newSpoken, replacement: newReplacement)
                                )
                                controller.persistSettings()
                                newSpoken = ""
                                newReplacement = ""
                            }
                        }
                        ForEach(controller.settings.dictionary) { entry in
                            HStack {
                                Text(entry.spoken).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.caption)
                                Text(entry.replacement).bold()
                                Spacer()
                                Button(role: .destructive) {
                                    controller.settings.dictionary.removeAll { $0.id == entry.id }
                                    controller.persistSettings()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("Snippets (Voice Expansions)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Trigger (e.g. my email)", text: $newTrigger)
                            TextField("Expansion", text: $newExpansion)
                            Button("Add") {
                                guard !newTrigger.isEmpty, !newExpansion.isEmpty else { return }
                                controller.settings.snippets.append(
                                    SnippetEntry(trigger: newTrigger, expansion: newExpansion)
                                )
                                controller.persistSettings()
                                newTrigger = ""
                                newExpansion = ""
                            }
                        }
                        ForEach(controller.settings.snippets) { snippet in
                            HStack {
                                Text(snippet.trigger).foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").font(.caption)
                                Text(snippet.expansion).lineLimit(2)
                                Spacer()
                                Button(role: .destructive) {
                                    controller.settings.snippets.removeAll { $0.id == snippet.id }
                                    controller.persistSettings()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Providers & Mic

private struct ProvidersMicTab: View {
    @Bindable var controller: AppController
    @State private var sttKeyInput = ""
    @State private var llmKeyInput = ""

    var body: some View {
        Form {
            Section("Hotkey & Clipboard") {
                Picker("Talk Key", selection: $controller.triggerKey) {
                    ForEach(TalkTriggerKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                Toggle("Preserve clipboard contents after paste", isOn: $controller.settings.preserveClipboard)
                    .onChange(of: controller.settings.preserveClipboard) { _, _ in controller.persistSettings() }
            }

            Section("Microphone") {
                Picker("Input Device", selection: $controller.settings.preferredMicUID) {
                    Text("System Default").tag("")
                    ForEach(controller.inputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .onChange(of: controller.settings.preferredMicUID) { _, _ in controller.persistSettings() }

                Button("Refresh Microphones") {
                    controller.refreshDevices()
                }
            }

            Section("Stage 1 — Speech-to-Text (STT)") {
                Picker("Provider", selection: $controller.settings.sttProvider) {
                    ForEach(STTProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: controller.settings.sttProvider) { _, newValue in
                    controller.settings.sttModel = newValue.defaultModel
                    controller.persistSettings()
                    loadKeys()
                }

                TextField("Model", text: $controller.settings.sttModel)
                    .onChange(of: controller.settings.sttModel) { _, _ in controller.persistSettings() }

                if controller.settings.sttProvider == .customOpenAI {
                    TextField("Base URL", text: $controller.settings.sttCustomBaseURL)
                        .onChange(of: controller.settings.sttCustomBaseURL) { _, _ in controller.persistSettings() }
                }

                HStack {
                    SecureField("API Key (stored in macOS Keychain)", text: $sttKeyInput)
                    Button("Save Key") {
                        let account = ProviderFactory.apiKeyAccount(forSTT: controller.settings.sttProvider)
                        controller.saveAPIKey(sttKeyInput, forAccount: account)
                    }
                }
            }

            Section("Stage 2 — AI Cleanup & Command Mode (LLM)") {
                Picker("Provider", selection: $controller.settings.llmProvider) {
                    ForEach(LLMProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: controller.settings.llmProvider) { _, newValue in
                    controller.settings.llmModel = newValue.defaultModel
                    controller.persistSettings()
                    loadKeys()
                }

                if controller.settings.llmProvider != .none {
                    TextField("Model", text: $controller.settings.llmModel)
                        .onChange(of: controller.settings.llmModel) { _, _ in controller.persistSettings() }

                    if controller.settings.llmProvider == .customOpenAI {
                        TextField("Base URL", text: $controller.settings.llmCustomBaseURL)
                            .onChange(of: controller.settings.llmCustomBaseURL) { _, _ in controller.persistSettings() }
                    }

                    if controller.settings.llmProvider.requiresAPIKey {
                        HStack {
                            SecureField("API Key (stored in macOS Keychain)", text: $llmKeyInput)
                            Button("Save Key") {
                                let account = ProviderFactory.apiKeyAccount(forLLM: controller.settings.llmProvider)
                                controller.saveAPIKey(llmKeyInput, forAccount: account)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            controller.refreshDevices()
            loadKeys()
        }
    }

    private func loadKeys() {
        let sttAccount = ProviderFactory.apiKeyAccount(forSTT: controller.settings.sttProvider)
        sttKeyInput = controller.apiKey(forAccount: sttAccount)

        let llmAccount = ProviderFactory.apiKeyAccount(forLLM: controller.settings.llmProvider)
        llmKeyInput = controller.apiKey(forAccount: llmAccount)
    }
}

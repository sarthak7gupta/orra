import AppKit
import AVFoundation
import OrraCore
import SwiftUI

enum DashboardTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case history = "History"
    case styles = "Styles"
    case autocomplete = "Autocomplete"
    case autocorrect = "Auto-Correct"
    case dictionary = "Dictionary & Snippets"
    case models = "Local Models"
    case providers = "Providers & Mic"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "waveform"
        case .history: return "clock"
        case .styles: return "textformat"
        case .autocomplete: return "sparkles"
        case .autocorrect: return "text.badge.checkmark"
        case .dictionary: return "book.closed"
        case .models: return "internaldrive"
        case .providers: return "slider.horizontal.3"
        }
    }

    var color: Color {
        switch self {
        case .home: return .orra
        case .history: return .gray
        case .styles: return .orange
        case .autocomplete: return .purple
        case .autocorrect: return .green
        case .dictionary: return .brown
        case .models: return .blue
        case .providers: return .indigo
        }
    }
}

struct DashboardView: View {
    @Bindable var controller: AppController
    @AppStorage("dashboardTab") private var selectedTab: DashboardTab = .home

    @State private var query = ""
    @State private var highlighted: String?
    @State private var scrollTarget: String?
    @FocusState private var searching: Bool

    private var results: [SettingsEntry] { SettingsEntry.matching(query) }

    private func open(_ entry: SettingsEntry) {
        selectedTab = entry.tab
        scrollTarget = entry.section
        query = ""
        searching = false
    }

    private func moveHighlight(_ step: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == highlighted } ?? 0
        highlighted = results[min(max(current + step, 0), results.count - 1)].id
    }

    @ViewBuilder private var searchResults: some View {
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            ScrollViewReader { proxy in
                List(results) { entry in
                    Button { open(entry) } label: {
                        HStack(spacing: 10) {
                            IconTile(systemName: entry.tab.icon, color: entry.tab.color, size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.title).lineLimit(2)
                                if entry.title != entry.tab.rawValue {
                                    Text(entry.tab.rawValue).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                    .listRowBackground(RoundedRectangle(cornerRadius: 6)
                        .fill(entry.id == highlighted ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
                        .padding(.horizontal, 10))
                    .accessibilityAddTraits(entry.id == highlighted ? .isSelected : [])
                }
                .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
    }

    private var pages: some View {
        List(DashboardTab.allCases, selection: $selectedTab) { tab in
            HStack(spacing: 10) {
                IconTile(systemName: tab.icon, color: tab.color, size: 24)
                Text(tab.rawValue)
                Spacer()
                if tab == .home, !controller.setupIssues.isEmpty {
                    let count = controller.setupIssues.count
                    let label = "\(count) setup \(count == 1 ? "step" : "steps") left"
                    Text("\(count)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(minWidth: 20, minHeight: 20)
                        .background(.orange, in: Circle())
                        .help(label)
                        .accessibilityLabel(label)
                }
            }
            .padding(.vertical, 2)
            .tag(tab)
        }
    }

    var body: some View {
        NavigationSplitView {
            // The field stays outside the part that changes, or it would lose focus after the first letter.
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .frame(width: 40, height: 40)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Orra").font(.title3.weight(.semibold))
                            Text("Voice & typing for your Mac").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsSearchField(query: $query, focus: $searching, move: moveHighlight) {
                        if let entry = results.first(where: { $0.id == highlighted }) { open(entry) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Group {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty { pages } else { searchResults }
                }
                .frame(maxHeight: .infinity)
                .listStyle(.sidebar)
            }
            .onChange(of: query) { _, _ in highlighted = results.first?.id }
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            ScrollViewReader { proxy in
                Group {
                    switch selectedTab {
                    case .home:
                        HomeTab(controller: controller)
                    case .history:
                        HistoryTab(controller: controller)
                    case .styles:
                        StylesTab(controller: controller)
                    case .autocomplete:
                        AutocompleteTab(controller: controller)
                    case .autocorrect:
                        AutocorrectTab(controller: controller)
                    case .dictionary:
                        DictionarySnippetsTab(controller: controller)
                    case .models:
                        LocalModelsTab(controller: controller)
                    case .providers:
                        ProvidersMicTab(controller: controller)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .groupBoxStyle(CardGroupBoxStyle())
                .navigationTitle(selectedTab.rawValue)
                .task(id: scrollTarget) {
                    guard let scrollTarget else { return }
                    // The page has to be laid out before it can scroll.
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo(scrollTarget, anchor: .top)
                    }
                    self.scrollTarget = nil
                }
                .onChange(of: selectedTab, initial: true) { _, tab in
                    guard tab == .home, scrollTarget == nil, !controller.setupIssues.isEmpty else { return }
                    let permissionsMissing = controller.microphoneStatus != .authorized
                        || (controller.settings.sttProvider == .appleSpeech && controller.speechRecognitionStatus != .authorized)
                        || !controller.accessibilityGranted
                        || !controller.inputMonitoringGranted
                    if !permissionsMissing {
                        scrollTarget = "Status"
                    }
                }
            }
        }
        .toggleStyle(OrraToggleStyle())
    }
}

/// A titled card that settings search can scroll to.
private struct SearchableBox<Content: View>: View {
    let title: String
    let anchor: String
    @ViewBuilder let content: Content

    init(_ title: String, anchor: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.anchor = anchor ?? title
        self.content = content()
    }

    var body: some View {
        GroupBox(title) { content }.id(anchor)
    }
}

// MARK: - Home

private struct HomeTab: View {
    @Bindable var controller: AppController
    @State private var scratch = ""
    @State private var highlightPulse = false
    @FocusState private var scratchFocused: Bool

    private var key: String { controller.settings.triggerKey.shortName }

    private var permissionsMissing: Bool {
        controller.microphoneStatus != .authorized
            || (controller.settings.sttProvider == .appleSpeech && controller.speechRecognitionStatus != .authorized)
            || !controller.accessibilityGranted
            || !controller.inputMonitoringGranted
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            Text("Hold")
                            KeyCap(text: key)
                            Text("and speak")
                        }
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityElement(children: .combine)
                        Text("Let go to insert. Ctrl + \(key) for hands-free. Esc to cancel.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(controller.isRecording ? "Stop" : "Test Dictation") {
                        controller.toggleManualRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orra)
                    .disabled((!controller.settings.dictationEnabled || controller.settings.paused) && !controller.isRecording)
                }

                SearchableBox(permissionsMissing ? "Finish setup" : "Permissions", anchor: "Permissions") {
                    let showHighlight = !controller.setupIssues.isEmpty
                    VStack(alignment: .leading, spacing: 0) {
                        PermissionRow(
                            icon: "mic.fill", color: .red,
                            title: "Microphone",
                            subtitle: "Hears your voice. Audio stays in memory.",
                            granted: controller.microphoneStatus == .authorized,
                            highlighted: showHighlight && controller.microphoneStatus != .authorized,
                            pulse: highlightPulse,
                            actionTitle: controller.microphoneStatus == .denied ? "Open Settings…" : "Turn On"
                        ) {
                            controller.requestMicrophoneAccess()
                        }
                        if controller.settings.sttProvider == .appleSpeech {
                            RowDivider()
                            PermissionRow(
                                icon: "waveform", color: .orange,
                                title: "Speech Recognition",
                                subtitle: "Turns speech into text on this Mac with Apple Speech.",
                                granted: controller.speechRecognitionStatus == .authorized,
                                highlighted: showHighlight && controller.speechRecognitionStatus != .authorized,
                                pulse: highlightPulse,
                                actionTitle: controller.speechRecognitionStatus == .notDetermined ? "Turn On" : "Open Settings…"
                            ) {
                                controller.requestSpeechRecognitionAccess()
                            }
                        }
                        RowDivider()
                        PermissionRow(
                            icon: "accessibility", color: .blue,
                            title: "Accessibility",
                            subtitle: "Types text at your cursor and reads text for suggestions.",
                            granted: controller.accessibilityGranted,
                            highlighted: showHighlight && !controller.accessibilityGranted,
                            pulse: highlightPulse,
                            actionTitle: "Open Settings…"
                        ) {
                            controller.promptAccessibilityAccess()
                        }
                        RowDivider()
                        PermissionRow(
                            icon: "keyboard.fill", color: .gray,
                            title: "Input Monitoring",
                            subtitle: "Listens for the \(controller.settings.triggerKey.displayName) key and Tab.",
                            granted: controller.inputMonitoringGranted,
                            highlighted: showHighlight && !controller.inputMonitoringGranted,
                            pulse: highlightPulse,
                            actionTitle: "Open Settings…"
                        ) {
                            controller.promptInputMonitoringAccess()
                        }
                        if (!controller.hotkeyActive && !controller.settings.paused) || !controller.accessibilityGranted || !controller.inputMonitoringGranted {
                            RowDivider()
                            HStack(spacing: 8) {
                                Text("Already on? Remove the old Orra entry in System Settings, add this copy, then relaunch.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Recheck") {
                                    controller.refreshPermissions()
                                    controller.startHotkeyMonitorIfPossible()
                                }
                                Button("Relaunch") { controller.relaunchApp() }
                            }
                            .controlSize(.small)
                            .padding(.vertical, 8)
                        }
                    }
                }

                SearchableBox("Control") {
                    VStack(alignment: .leading, spacing: 0) {
                        FeatureToggle(
                            icon: "pause.fill", color: .orange, title: "Pause Orra",
                            subtitle: controller.settings.paused
                                ? "\(controller.statusText). Orra isn’t listening, reading or correcting anything."
                                : "Stops every feature until you turn this off.",
                            isOn: Binding(
                                get: { controller.settings.paused },
                                set: { controller.setPaused($0) }
                            )
                        )
                        RowDivider()
                        FeatureToggle(
                            icon: "lock.fill", color: .blue, title: "Local Only",
                            subtitle: controller.settings.localOnly
                                ? "Your voice and text are processed on this Mac. Cloud providers are blocked."
                                : "Off. Features may use the cloud providers you chose.",
                            isOn: Binding(
                                get: { controller.settings.localOnly },
                                set: { controller.setLocalOnly($0) }
                            )
                        )
                    }
                }

                SearchableBox("Features") {
                    VStack(alignment: .leading, spacing: 0) {
                        FeatureToggle(
                            icon: "waveform", color: .orra, title: "Voice Dictation",
                            subtitle: controller.settings.dictationEnabled
                                ? "Hold \(key) to talk · \(controller.settings.sttProvider.displayName)"
                                : "Off. The hotkey is paused.",
                            isOn: Binding(
                                get: { controller.settings.dictationEnabled },
                                set: { controller.settings.dictationEnabled = $0; controller.persistSettings() }
                            )
                        )
                        HStack {
                            Text("Hotkey").foregroundStyle(controller.settings.dictationEnabled ? .primary : .secondary)
                            Spacer()
                            Picker("Dictation Hotkey", selection: Binding(
                                get: { controller.settings.triggerKey },
                                set: { controller.settings.triggerKey = $0; controller.persistSettings() }
                            )) {
                                ForEach(TalkTriggerKey.allCases) { key in
                                    Text(key.displayName).tag(key)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 190)
                            .disabled(!controller.settings.dictationEnabled)
                        }
                        .padding(.leading, 42)
                        .padding(.bottom, 8)
                        RowDivider()
                        FeatureToggle(
                            icon: "text.cursor", color: .purple, title: "Text Completion",
                            subtitle: controller.settings.autocomplete.enabled
                                ? "Press \(controller.settings.autocomplete.acceptKey.displayName) to accept a word · \(controller.settings.autocompleteModelName)"
                                : "Off. No suggestions while you type.",
                            isOn: Binding(
                                get: { controller.settings.autocomplete.enabled },
                                set: { controller.settings.autocomplete.enabled = $0; controller.persistSettings() }
                            )
                        )
                        let visualAvailable = controller.settings.autocomplete.enabled && controller.settings.autocomplete.usesLocalBaseModel
                        FeatureToggle(
                            icon: "text.viewfinder", color: .teal, title: "Visual Context",
                            subtitle: !visualAvailable
                                ? "Needs Text Completion with Qwen 3.5 2B or your own model file."
                                : controller.settings.autocomplete.visualContextEnabled
                                    ? "Reads only the window you’re typing in, on this Mac. Needs Screen Recording."
                                    : "Off. Suggestions use your draft and Accessibility text.",
                            isOn: Binding(
                                get: { controller.settings.autocomplete.visualContextEnabled },
                                set: { controller.setVisualContext($0) }
                            )
                        )
                        .padding(.leading, 42)
                        .disabled(!visualAvailable)
                        RowDivider()
                        FeatureToggle(
                            icon: "wand.and.stars", color: .indigo, title: "Edit Selected Text",
                            subtitle: !controller.settings.editEnabled
                                ? "Off. Selected text is left alone."
                                : controller.canEdit
                                    ? "Select text and press ⌃⌥E, or hold \(key) and say “make this shorter”."
                                    : "Needs Qwen 3.5 2B from Local Models, or a cleanup provider.",
                            isOn: Binding(
                                get: { controller.settings.editEnabled },
                                set: { controller.settings.editEnabled = $0; controller.persistSettings() }
                            )
                        )
                        RowDivider()
                        FeatureToggle(
                            icon: "textformat.abc.dottedunderline", color: .green, title: "Auto-Correct",
                            subtitle: controller.settings.autocorrect.enabled
                                ? "Offline. Learns your words. Press ⌫ to undo a fix."
                                : "Off. No automatic typo fixes.",
                            isOn: Binding(
                                get: { controller.settings.autocorrect.enabled },
                                set: { controller.settings.autocorrect.enabled = $0; controller.persistSettings() }
                            )
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Try it")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $scratch)
                            .font(.title3)
                            .scrollContentBackground(.hidden)
                            .focused($scratchFocused)
                            .onChange(of: scratchFocused) { _, focused in AccessibilityBridge.testAreaFocused = focused }
                            .onDisappear { AccessibilityBridge.testAreaFocused = false }
                            .accessibilityLabel("Test area")
                        if scratch.isEmpty {
                            Text("Click here, then hold \(key) and talk, or start typing and press Tab.")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(minHeight: 120)
                    .padding(12)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(scratchFocused ? Color.orra : Color(nsColor: .separatorColor), lineWidth: scratchFocused ? 2 : 1)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if !scratch.isEmpty {
                            Button("Clear") { scratch = "" }
                                .controlSize(.small)
                                .padding(10)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        TryCard(icon: "mic.fill", color: .orra, title: "Dictate", detail: "Hold \(key) and talk")
                        TryCard(icon: "hand.raised.fill", color: .orange, title: "Hands-free", detail: "Ctrl + \(key), talk, then \(key) to stop")
                        TryCard(icon: "arrow.right.to.line", color: .purple, title: "Complete", detail: "Type, then press Tab")
                        TryCard(icon: "delete.left.fill", color: .green, title: "Undo a fix", detail: "Press ⌫ right after a correction")
                    }
                }

                SearchableBox("Status") {
                    let issues = controller.setupIssues
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Circle().fill(issues.isEmpty && !controller.settings.paused ? .green : .orange).frame(width: 8, height: 8)
                            Text(controller.statusText).font(.body.weight(.medium))
                            Spacer()
                            Button("Test Models") { controller.checkModels(manual: true) }
                                .disabled(controller.settings.paused || controller.checkingModels || controller.isProcessing || controller.isRecording)
                                .controlSize(.small)
                        }
                        if controller.usesExternalModels {
                            Text("Test Models sends one second of silence or a short sample prompt to the selected providers. Usage charges may apply.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(issues, id: \.self) { issue in
                            HStack(spacing: 8) {
                                Circle().fill(.orange).frame(width: 7, height: 7)
                                Text(issue).font(.callout).foregroundStyle(.primary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.orange.opacity(highlightPulse ? 0.22 : 0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.orange.opacity(highlightPulse ? 0.55 : 0.30), lineWidth: 1)
                            )
                        }
                        if issues.isEmpty, let latest = controller.history.first {
                            HStack(alignment: .top, spacing: 8) {
                                Text("Latest: \(latest.finalText)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                    .textSelection(.enabled)
                                Spacer()
                                Button("Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(latest.finalText, forType: .string)
                                }
                                .controlSize(.mini)
                            }
                        }
                        if let error = controller.lastError {
                            Text(error).font(.callout).foregroundStyle(.red)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Your numbers")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                        StatCard(icon: "text.word.spacing", color: .orra, title: "Words (7d)", value: "\(controller.wordsThisWeek)")
                        StatCard(icon: "speedometer", color: .orange, title: "Avg WPM", value: "\(controller.averageWPM)")
                        StatCard(icon: "clock.fill", color: .blue, title: "Time Saved", value: "\(controller.estimatedMinutesSaved) min")
                        StatCard(icon: "waveform", color: .pink, title: "Dictations", value: "\(controller.history.count)")
                        StatCard(icon: "arrow.right.to.line", color: .purple, title: "Tab Words", value: "\(controller.tabWordsAccepted)")
                        StatCard(icon: "character.cursor.ibeam", color: .indigo, title: "Chars Saved", value: "\(controller.tabCharactersSaved)")
                        StatCard(icon: "checkmark.seal.fill", color: .green, title: "Auto-Fixes", value: "\(controller.autocorrectProfile.totalCorrectionsApplied)")
                        StatCard(icon: "book.closed.fill", color: .brown, title: "Learned Words", value: "\(controller.autocorrectProfile.vocabulary.count)")
                    }
                }

                if controller.settings.triggerKey == .fnGlobe {
                    HStack(spacing: 10) {
                        IconTile(systemName: "globe", color: .gray, size: 24)
                        Text("For cleanest Fn dictation, set \"Press 🌐 key to\" → \"Do Nothing\" in Keyboard Settings.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Keyboard Settings…") { controller.openSystemSettings(.keyboard) }
                            .controlSize(.small)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 880, alignment: .leading)
        }
        .onAppear {
            controller.refreshPermissions()
            controller.startHotkeyMonitorIfPossible()
        }
        .task {
            guard !controller.setupIssues.isEmpty else { return }
            highlightPulse = true
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.easeOut(duration: 0.5)) {
                highlightPulse = false
            }
        }
    }
}

private struct RowDivider: View {
    var body: some View { Divider().padding(.leading, 42) }
}

private struct FeatureToggle: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemName: icon, color: color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .tint(.orra)
                .labelsHidden()
        }
        .padding(.vertical, 8)
    }
}

private struct TryCard: View {
    let icon: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Text(detail).font(.body.weight(.medium))
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
        .accessibilityElement(children: .combine)
    }
}

private struct StatCard: View {
    let icon: String
    let color: Color
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
                Text(title).font(.caption).foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.bold().monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.2)))
        .accessibilityElement(children: .combine)
    }
}

private struct PermissionRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String
    let granted: Bool
    var highlighted: Bool = false
    var pulse: Bool = false
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            IconTile(systemName: icon, color: color, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.body.weight(.medium))
                    if highlighted {
                        Circle().fill(.orange).frame(width: 7, height: 7)
                    }
                }
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                // Green on the icon only: green text fails contrast on light backgrounds.
                Label {
                    Text("Allowed").foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                .font(.callout.weight(.medium))
            } else {
                Button(actionTitle, action: action)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, highlighted ? 8 : 0)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? Color.orange.opacity(pulse ? 0.22 : 0.10) : .clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? Color.orange.opacity(pulse ? 0.55 : 0.30) : .clear, lineWidth: 1)
        )
        .padding(.vertical, highlighted ? 2 : 0)
    }
}

// MARK: - History

private struct HistoryTab: View {
    @Bindable var controller: AppController
    @State private var searchText = ""

    @State private var pendingDeletion: HistoryEntry?
    @State private var deletionFailed = false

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
            .padding([.horizontal, .top], 16)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("Save history on this Mac", isOn: $controller.settings.saveHistory)
                    .onChange(of: controller.settings.saveHistory) { _, _ in controller.persistSettings() }
                if !controller.settings.saveHistory {
                    Text("New dictations stay here until Orra quits, so you can still copy them. Dictations you already saved are kept until you clear them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)

            Divider()

            if filtered.isEmpty && !controller.history.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else if filtered.isEmpty {
                ContentUnavailableView(
                    "No Dictations Yet",
                    systemImage: "waveform",
                    description: Text("Hold \(controller.settings.triggerKey.displayName) anywhere to dictate.")
                )
            } else {
                List(filtered) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(entry.wasCommandMode ? "Command Mode" : entry.style.displayName)
                                .font(.caption.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                            Text(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.finalText, forType: .string)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .labelStyle(.titleAndIcon)
                            }
                            .buttonStyle(.borderless)
                            .help("Copy transcription")
                            Button(role: .destructive) {
                                pendingDeletion = entry
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Delete history entry")
                            .help("Delete this entry")
                        }
                        Text(entry.finalText)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .confirmationDialog("Delete this history entry?",
                            isPresented: Binding(get: { pendingDeletion != nil },
                                                 set: { if !$0 { pendingDeletion = nil } }),
                            titleVisibility: .visible, presenting: pendingDeletion) { entry in
            Button("Delete Entry", role: .destructive) {
                deletionFailed = !controller.deleteHistoryEntry(id: entry.id)
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.finalText.prefix(100) + (entry.finalText.count > 100 ? "…" : ""))
        }
        .alert("Couldn’t delete this entry", isPresented: $deletionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Orra couldn’t save the change. Your history is unchanged.")
        }
    }
}

// MARK: - Styles

private struct StylesTab: View {
    @Bindable var controller: AppController
    @State private var installedPresets: [String] = []
    @State private var showPresets = false

    /// A changed preset becomes a rule above. Removing that rule brings the preset back.
    private var presets: [String] {
        installedPresets.filter { app in
            !controller.settings.appStyleRules.contains { $0.appIdentifier.caseInsensitiveCompare(app) == .orderedSame }
        }
    }

    private func setStyle(_ style: DictationStyle, for app: String, replace: Bool = true) {
        if let index = controller.settings.appStyleRules.firstIndex(where: { $0.appIdentifier.caseInsensitiveCompare(app) == .orderedSame }) {
            guard replace else { return }
            controller.settings.appStyleRules[index].style = style
        } else {
            controller.settings.appStyleRules.append(AppStyleRule(appIdentifier: app, style: style))
        }
        controller.persistSettings()
    }

    private func stylePicker(_ app: String, style: DictationStyle) -> some View {
        Picker("Style", selection: Binding(get: { style }, set: { setStyle($0, for: app) })) {
            ForEach(DictationStyle.allCases) { Text($0.displayName).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private var languageNote: String? {
        let several = controller.settings.languages.count > 1
        switch controller.settings.sttProvider {
        case .parakeet: return "Parakeet always detects the language itself, so this has no effect with it."
        case .tinyasr: return several ? "TinyASR listens for one language at a time (English, Russian, or Ukrainian) and uses your first choice." : nil
        case .localWhisper where controller.settings.sttModel.contains(".en"): return "The selected Whisper model only understands English."
        case .localWhisper: return several ? "Whisper detects the language. If it hears one you didn’t choose, it tries again with yours." : nil
        case .appleSpeech:
            let locale = AppleSpeechSTTProvider.resolvedLocale(for: controller.settings.languages)
            return several || controller.settings.languages.isEmpty
                ? "Apple Speech listens for one language at a time. It will use \(SpeechLanguage.name(locale.identifier))." : nil
        case .gemini: return nil
        case .groq, .openAI, .customOpenAI:
            return several ? "This service accepts one language. With several chosen, it detects the language itself." : nil
        }
    }

    var body: some View {
        Form {
            SearchableSection("Default Style") {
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

            SearchableSection("App Styles") {
                Toggle("Switch style by app", isOn: $controller.settings.appAwareStylesEnabled)
                    .onChange(of: controller.settings.appAwareStylesEnabled) { _, _ in controller.persistSettings() }
                Text(controller.settings.style == .raw
                     ? "The default style is Raw, so every app stays Raw."
                     : controller.settings.llmProvider == .none
                        ? "Apps not listed use the default style. Dictation cleanup is off, so styles only shape Tab suggestions until you choose a cleanup provider in Providers & Mic."
                        : "Apps not listed use the default style.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if controller.settings.appAwareStylesEnabled {
                    ForEach(controller.settings.appStyleRules) { rule in
                        HStack {
                            AppLabel(identifier: rule.appIdentifier)
                            Spacer()
                            stylePicker(rule.appIdentifier, style: rule.style)
                            RemoveButton {
                                controller.settings.appStyleRules.removeAll { $0.id == rule.id }
                                controller.persistSettings()
                            }
                        }
                    }
                    AddAppRow(acceptsNames: true) { app in
                        setStyle(AppContextResolver.builtInBundleStyles[app] ?? .clean, for: app, replace: false)
                    }
                    // A DisclosureGroup never opens in this form, by click or by VoiceOver.
                    Button { showPresets.toggle() } label: {
                        HStack {
                            Image(systemName: showPresets ? "chevron.down" : "chevron.right")
                                .font(.caption.weight(.semibold))
                                .frame(width: 12)
                            Text("Presets for apps on this Mac (\(presets.count))")
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(showPresets ? "Expanded" : "Collapsed")
                    if showPresets {
                        ForEach(presets, id: \.self) { app in
                            HStack {
                                AppLabel(identifier: app)
                                Spacer()
                                stylePicker(app, style: AppContextResolver.builtInBundleStyles[app] ?? .clean)
                            }
                        }
                    }
                }
            }

            SearchableSection("Screen Context") {
                Toggle("Use screen context", isOn: $controller.settings.includeScreenContext)
                    .onChange(of: controller.settings.includeScreenContext) { _, _ in controller.persistSettings() }
                Text("On-device Tab suggestions can use visible text above the typing field. This conversation context stays on your Mac. "
                     + (controller.settings.llmProvider == .none ? "" : "Dictation can send the window title and nearby draft text to \(controller.settings.llmProvider.displayName). ")
                     + "Never reads password fields or password managers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SearchableSection("Private Apps") {
                Text("Orra never reads the screen or selected text in these apps, and Tab suggestions and Auto-Correct stay off. Common password managers are always private.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                AppList(identifiers: Binding(
                    get: { controller.settings.excludedBundleIDs },
                    set: { controller.settings.excludedBundleIDs = $0; controller.persistSettings() }
                ))
            }

            SearchableSection("Insertion Mode") {
                Picker("Dictation delivery", selection: $controller.settings.insertionMode) {
                    ForEach(DictationInsertionMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: controller.settings.insertionMode) { _, _ in controller.persistSettings() }

                Text("All at once polishes full context and self-corrections. Sentence by sentence inserts after each ~1.2 s pause — ideal for long hands-free dictation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SearchableSection("Command Mode") {
                TextField("Wake phrase", text: $controller.settings.wakePhrase, prompt: Text("Hey Orra"))
                    .onChange(of: controller.settings.wakePhrase) { _, _ in controller.persistSettings() }
                Text("Select text, hold your talk key and say an edit, like \"make this shorter\" or \"translate this to Spanish\". For other requests, start with the wake phrase. Edits use your cleanup provider, or on-device Qwen when cleanup is off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SearchableSection("Language") {
                LanguagePicker(selection: $controller.settings.languages)
                    .onChange(of: controller.settings.languages) { _, _ in controller.persistSettings() }
                if let languageNote {
                    Text(languageNote).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .padding(8)
        .onAppear {
            installedPresets = AppContextResolver.builtInBundleStyles
                .compactMap { id, style in InstalledApps.url(for: id).map { (id, style.displayName, $0.lastPathComponent) } }
                .sorted { ($0.1, $0.2.lowercased()) < ($1.1, $1.2.lowercased()) }
                .map(\.0)
        }
    }
}

// MARK: - Autocomplete

private struct AutocompleteTab: View {
    @Bindable var controller: AppController
    @State private var apiKeyInput = ""
    @State private var savedBadge = false
    @State private var screenAccess = false

    var body: some View {
        Form {
            SearchableSection("Context-Aware Tab Autocomplete") {
                Toggle("Enable inline Tab autocomplete", isOn: $controller.settings.autocomplete.enabled)
                    .onChange(of: controller.settings.autocomplete.enabled) { _, _ in controller.persistSettings() }

                Text(controller.settings.autocomplete.usesLocalBaseModel
                     ? "The model uses up to 14,000 characters before the cursor and 200 after it, within its on-device context window. Your draft stays on this Mac."
                     : "Sends up to 500 characters before and 200 after the cursor to \(controller.settings.autocomplete.provider.displayName) when you pause typing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Skips supported IDEs, terminals, password managers and secure fields. Requires Accessibility for Tab acceptance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Accept Key", selection: $controller.settings.autocomplete.acceptKey) {
                    ForEach(AutocompleteAcceptKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .onChange(of: controller.settings.autocomplete.acceptKey) { _, _ in controller.persistSettings() }

                Picker("Prediction Length", selection: $controller.settings.autocomplete.predictionLength) {
                    ForEach(AutocompletePredictionLength.allCases) { length in
                        Text(controller.settings.autocomplete.usesLocalBaseModel && length == .medium
                             ? "Medium (up to 7 words)" : length.displayName).tag(length)
                    }
                }
                .onChange(of: controller.settings.autocomplete.predictionLength) { _, _ in controller.persistSettings() }

                if controller.settings.autocomplete.usesLocalBaseModel {
                    Toggle("Predict while typing", isOn: $controller.settings.autocomplete.predictWhileTyping)
                        .onChange(of: controller.settings.autocomplete.predictWhileTyping) { _, _ in controller.persistSettings() }
                }
                if !controller.settings.autocomplete.predictsAhead {
                    HStack {
                        Text("Pause Debounce: \(controller.settings.autocomplete.debounceMilliseconds) ms")
                        Slider(
                            value: Binding(
                                get: { Double(controller.settings.autocomplete.debounceMilliseconds) },
                                set: {
                                    controller.settings.autocomplete.debounceMilliseconds = Int($0)
                                    controller.persistSettings()
                                }
                            ),
                            in: 150...800,
                            step: 25
                        )
                    }
                }
            }

            if controller.settings.autocomplete.usesLocalBaseModel {
                SearchableSection("Visual Context") {
                    Toggle("Read text from the window you’re typing in", isOn: $controller.settings.autocomplete.visualContextEnabled)
                        .onChange(of: controller.settings.autocomplete.visualContextEnabled) { _, enabled in
                            controller.persistSettings()
                            screenAccess = enabled && CGPreflightScreenCaptureAccess()
                        }
                    Text("While you type, Orra captures only the window with your text field and reads the text above that field. It never captures other windows or the rest of the screen. Only the on-device model receives the text. Images are never saved. Exclude apps with sensitive content below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if controller.settings.autocomplete.visualContextEnabled {
                        if screenAccess {
                            Label("Screen Recording access granted", systemImage: "checkmark.circle")
                        } else {
                            Text("Screen Recording access is needed for visual context. Regular suggestions still work. If macOS asks, quit and reopen Orra after granting access.")
                                .font(.caption)
                            Button("Allow Screen Recording…") {
                                screenAccess = CGRequestScreenCaptureAccess()
                                if !screenAccess { controller.openSystemSettings(.screenRecording) }
                            }
                        }
                    }
                }
                .onAppear {
                    screenAccess = controller.settings.autocomplete.visualContextEnabled && CGPreflightScreenCaptureAccess()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    screenAccess = controller.settings.autocomplete.visualContextEnabled && CGPreflightScreenCaptureAccess()
                }
            }

            SearchableSection("Dedicated Fast Model") {
                Picker("Provider", selection: $controller.settings.autocomplete.provider) {
                    ForEach(LLMProviderKind.allCases.filter { $0 != .none }) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .onChange(of: controller.settings.autocomplete.provider) { _, newValue in
                    controller.settings.autocomplete.model = newValue == .groq ? "llama-3.1-8b-instant" : newValue.defaultModel
                    controller.persistSettings()
                    loadKey()
                }

                if controller.settings.autocomplete.provider == .managed {
                    LocalTextPicker(controller: controller, selection: $controller.settings.autocomplete.model)
                } else {
                    TextField("Fast Model", text: $controller.settings.autocomplete.model)
                        .onChange(of: controller.settings.autocomplete.model) { _, _ in controller.persistSettings() }
                }

                if controller.settings.autocomplete.provider == .customOpenAI {
                    TextField("Base URL (https:// or http://localhost)", text: $controller.settings.autocomplete.customBaseURL)
                        .onChange(of: controller.settings.autocomplete.customBaseURL) { _, _ in
                            controller.persistSettings()
                            loadKey()
                        }
                }

                if controller.settings.autocomplete.provider.requiresAPIKey || controller.settings.autocomplete.provider == .customOpenAI {
                    HStack {
                        SecureField("API Key (shared in macOS Keychain)", text: $apiKeyInput)
                        Button(savedBadge ? "Saved ✓" : "Save Key") {
                            let account = ProviderFactory.apiKeyAccount(
                                forLLM: controller.settings.autocomplete.provider,
                                customBaseURL: controller.settings.autocomplete.customBaseURL
                            )
                            if controller.saveAPIKey(apiKeyInput, forAccount: account) {
                                savedBadge = true
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.5))
                                    savedBadge = false
                                }
                            }
                        }
                    }
                }
            }

            SearchableSection("Disabled Apps (In Addition to IDEs & Terminals)") {
                AppList(identifiers: Binding(
                    get: { controller.settings.autocomplete.disabledBundleIDs },
                    set: { controller.settings.autocomplete.disabledBundleIDs = $0; controller.persistSettings() }
                ))
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .onAppear { loadKey() }
    }

    private func loadKey() {
        let account = ProviderFactory.apiKeyAccount(
            forLLM: controller.settings.autocomplete.provider,
            customBaseURL: controller.settings.autocomplete.customBaseURL
        )
        apiKeyInput = controller.apiKey(forAccount: account)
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
                SearchableBox("Dictionary (Custom Spellings)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Spoken (e.g. aura)", text: $newSpoken)
                            TextField("Replacement (e.g. Orra)", text: $newReplacement)
                            Button("Add") {
                                let spoken = newSpoken.trimmingCharacters(in: .whitespacesAndNewlines)
                                let replacement = newReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !spoken.isEmpty, !replacement.isEmpty else { return }
                                controller.settings.dictionary.append(
                                    DictionaryEntry(spoken: spoken, replacement: replacement)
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

                SearchableBox("Snippets (Voice Expansions)") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            TextField("Trigger (e.g. my email)", text: $newTrigger)
                            TextField("Expansion", text: $newExpansion)
                            Button("Add") {
                                let trigger = newTrigger.trimmingCharacters(in: .whitespacesAndNewlines)
                                let expansion = newExpansion.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trigger.isEmpty, !expansion.isEmpty else { return }
                                controller.settings.snippets.append(
                                    SnippetEntry(trigger: trigger, expansion: expansion)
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
    @State private var sttSavedBadge = false
    @State private var llmSavedBadge = false

    var body: some View {
        Form {
            SearchableSection("Hotkey & Launch") {
                Picker("Talk Key", selection: $controller.settings.triggerKey) {
                    ForEach(TalkTriggerKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .onChange(of: controller.settings.triggerKey) { _, _ in controller.persistSettings() }

                Toggle("Launch Orra at login", isOn: Binding(
                    get: { controller.launchAtLoginEnabled },
                    set: { controller.setLaunchAtLogin($0) }
                ))
            }

            SearchableSection("Microphone & Audio Hygiene") {
                Picker("Input Device", selection: $controller.settings.preferredMicUID) {
                    Text("System Default").tag("")
                    ForEach(controller.inputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .onChange(of: controller.settings.preferredMicUID) { _, _ in controller.persistSettings() }

                Toggle("AirPods HFP Protection (prefer Built-in Mic over Bluetooth)", isOn: $controller.settings.avoidBluetoothHFP)
                    .onChange(of: controller.settings.avoidBluetoothHFP) { _, _ in controller.persistSettings() }

                Toggle("Auto-duck system audio while dictating", isOn: $controller.settings.autoDuckAudio)
                    .onChange(of: controller.settings.autoDuckAudio) { _, _ in controller.persistSettings() }

                Button("Refresh Microphones") {
                    controller.refreshDevices()
                }
            }

            SearchableSection("Stage 1 — Speech-to-Text (STT)") {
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

                if controller.settings.sttProvider == .appleSpeech {
                    HStack {
                        Text("Zero-download on-device transcription via Apple Speech.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if controller.speechRecognitionStatus != .authorized {
                            Button("Enable Speech Recognition") {
                                controller.requestSpeechRecognitionAccess()
                            }
                            .controlSize(.small)
                        } else if !AppleSpeechSTTProvider.supportsOnDevice(languages: controller.settings.languages) {
                            Label("Offline asset unavailable", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Label("On-device speech available", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                } else if controller.settings.sttProvider == .localWhisper {
                    Picker("Local Model", selection: $controller.settings.sttModel) {
                        ForEach(LocalWhisperModel.allCases) { model in
                            Text(model.displayName).tag(model.rawValue)
                        }
                        CustomModelOptions(models: controller.settings.customModels.filter(\.speech))
                    }
                    .onChange(of: controller.settings.sttModel) { _, _ in controller.persistSettings() }

                    AddModelButton(controller: controller, speech: true) { controller.settings.sttModel = $0.id }
                    Text("Install, update or remove Whisper models in Local Models.")
                        .font(.caption)
                } else if controller.settings.sttProvider == .parakeet {
                    if controller.downloadedModels.contains(.parakeet) {
                        Text("Parakeet TDT v3 · Automatic language detection")
                    } else {
                        Text("Install Parakeet in Local Models first.").foregroundStyle(.orange)
                    }
                } else if controller.settings.sttProvider == .tinyasr {
                    if controller.downloadedModels.contains(.tinyasr) {
                        Text("TinyASR · Fast offline · English, Russian & Ukrainian")
                    } else {
                        Text("Install TinyASR in Local Models first.").foregroundStyle(.orange)
                    }
                } else {
                    TextField("Model", text: $controller.settings.sttModel)
                        .onChange(of: controller.settings.sttModel) { _, _ in controller.persistSettings() }

                    if controller.settings.sttProvider == .customOpenAI {
                        TextField("Base URL (https:// or http://localhost)", text: $controller.settings.sttCustomBaseURL)
                            .onChange(of: controller.settings.sttCustomBaseURL) { _, _ in
                                controller.persistSettings()
                                loadKeys()
                            }
                    }

                    HStack {
                        SecureField("API Key (stored in macOS Keychain)", text: $sttKeyInput)
                        Button(sttSavedBadge ? "Saved ✓" : "Save Key") {
                            let account = ProviderFactory.apiKeyAccount(
                                forSTT: controller.settings.sttProvider,
                                customBaseURL: controller.settings.sttCustomBaseURL
                            )
                            if controller.saveAPIKey(sttKeyInput, forAccount: account) {
                                loadKeys()
                                flashSTTSaved()
                            }
                        }
                    }
                }
            }

            SearchableSection("Stage 2 — AI Cleanup & Command Mode (LLM)") {
                let sameModel = controller.settings.cleanupUsesAutocompleteModel
                Picker("Provider", selection: cleanupProvider) {
                    if controller.settings.autocomplete.enabled || sameModel {
                        Text("Same as Autocomplete").tag(LLMProviderKind?.none)
                        Divider()
                    }
                    ForEach(LLMProviderKind.allCases) { kind in
                        Text(kind.displayName).tag(Optional(kind))
                    }
                }

                if sameModel {
                    Text(controller.settings.autocomplete.provider == .managed
                         ? "Uses \(controller.settings.autocompleteModelName) on this Mac. One loaded model does both jobs. Change it in Autocomplete."
                         : "Uses \(controller.settings.autocomplete.provider.displayName) · \(controller.settings.autocompleteModelName). Change it in Autocomplete.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if controller.settings.llmProvider != .none {
                    if controller.settings.llmProvider == .managed {
                        LocalTextPicker(controller: controller, selection: $controller.settings.llmModel)
                    } else {
                        TextField("Model", text: $controller.settings.llmModel)
                            .onChange(of: controller.settings.llmModel) { _, _ in controller.persistSettings() }
                    }

                    if controller.settings.llmProvider == .customOpenAI {
                        TextField("Base URL (https:// or http://localhost)", text: $controller.settings.llmCustomBaseURL)
                            .onChange(of: controller.settings.llmCustomBaseURL) { _, _ in
                                controller.persistSettings()
                                loadKeys()
                            }
                    }

                    if controller.settings.llmProvider.requiresAPIKey || controller.settings.llmProvider == .customOpenAI {
                        HStack {
                            SecureField(
                                controller.settings.llmProvider == .customOpenAI
                                    ? "API Key (optional for localhost)"
                                    : "API Key (stored in macOS Keychain)",
                                text: $llmKeyInput
                            )
                            Button(llmSavedBadge ? "Saved ✓" : "Save Key") {
                                let account = ProviderFactory.apiKeyAccount(
                                    forLLM: controller.settings.llmProvider,
                                    customBaseURL: controller.settings.llmCustomBaseURL
                                )
                                if controller.saveAPIKey(llmKeyInput, forAccount: account) {
                                    loadKeys() // Syncs shared accounts (e.g. Groq/OpenAI)
                                    flashLLMSaved()
                                }
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .onAppear {
            controller.refreshDevices()
            loadKeys()
        }
    }

    /// Nil means the same model as autocomplete.
    private var cleanupProvider: Binding<LLMProviderKind?> {
        Binding {
            controller.settings.cleanupUsesAutocompleteModel ? nil : controller.settings.llmProvider
        } set: { kind in
            controller.settings.cleanupUsesAutocompleteModel = kind == nil
            if let kind {
                controller.settings.llmProvider = kind
                controller.settings.llmModel = kind.defaultModel
            }
            controller.persistSettings()
            loadKeys()
        }
    }

    private func loadKeys() {
        let sttAccount = ProviderFactory.apiKeyAccount(
            forSTT: controller.settings.sttProvider,
            customBaseURL: controller.settings.sttCustomBaseURL
        )
        sttKeyInput = controller.apiKey(forAccount: sttAccount)

        let llmAccount = ProviderFactory.apiKeyAccount(
            forLLM: controller.settings.llmProvider,
            customBaseURL: controller.settings.llmCustomBaseURL
        )
        llmKeyInput = controller.apiKey(forAccount: llmAccount)
    }

    private func flashSTTSaved() {
        sttSavedBadge = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            sttSavedBadge = false
        }
    }

    private func flashLLMSaved() {
        llmSavedBadge = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            llmSavedBadge = false
        }
    }
}

// MARK: - Auto-Correct

private struct AutocorrectTab: View {
    @Bindable var controller: AppController
    @State private var confirmReset = false

    private var topPatterns: [(typo: String, entry: LearnedTypoPattern)] {
        controller.autocorrectProfile.typoPatterns
            .map { (typo: $0.key, entry: $0.value) }
            .sorted {
                if $0.entry.count != $1.entry.count { return $0.entry.count > $1.entry.count }
                return $0.entry.lastUsed > $1.entry.lastUsed
            }
            .prefix(20)
            .map { $0 }
    }

    private var topVocabulary: [(key: String, entry: LearnedWord)] {
        controller.autocorrectProfile.vocabulary
            .filter { $0.value.count >= AutocorrectEngine.minPersonalVocabProtectCount }
            .map { (key: $0.key, entry: $0.value) }
            .sorted {
                if $0.entry.count != $1.entry.count { return $0.entry.count > $1.entry.count }
                return $0.entry.lastUsed > $1.entry.lastUsed
            }
            .prefix(25)
            .map { $0 }
    }

    var body: some View {
        Form {
            SearchableSection("Local Learning Auto-Correct") {
                Toggle("Enable system-wide auto-correct", isOn: $controller.settings.autocorrect.enabled)
                    .onChange(of: controller.settings.autocorrect.enabled) { _, _ in controller.persistSettings() }

                Toggle("Learn my personal vocabulary (names, jargon, casing)", isOn: $controller.settings.autocorrect.learnVocabulary)
                    .disabled(!controller.settings.autocorrect.enabled)
                    .onChange(of: controller.settings.autocorrect.learnVocabulary) { _, _ in controller.persistSettings() }

                Toggle("Learn my typing patterns (recurring typos & word pairs)", isOn: $controller.settings.autocorrect.learnTypingPatterns)
                    .disabled(!controller.settings.autocorrect.enabled)
                    .onChange(of: controller.settings.autocorrect.learnTypingPatterns) { _, _ in controller.persistSettings() }

                Toggle("Press Backspace immediately to undo & never repeat", isOn: $controller.settings.autocorrect.undoOnBackspace)
                    .disabled(!controller.settings.autocorrect.enabled)
                    .onChange(of: controller.settings.autocorrect.undoOnBackspace) { _, _ in controller.persistSettings() }

                Text("100% on-device with zero network calls. Automatically skipped in IDEs, terminals, password managers, secure fields, URLs, and code identifiers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SearchableSection("Learned Profile (On This Mac)") {
                HStack(spacing: 12) {
                    StatCard(icon: "book.closed.fill", color: .brown, title: "Vocabulary", value: "\(controller.autocorrectProfile.vocabulary.count)")
                    StatCard(icon: "keyboard.fill", color: .orange, title: "Typo Patterns", value: "\(controller.autocorrectProfile.typoPatterns.count)")
                    StatCard(icon: "link", color: .blue, title: "Word Pairs", value: "\(controller.autocorrectProfile.bigrams.count)")
                    StatCard(icon: "checkmark.seal.fill", color: .green, title: "Corrected", value: "\(controller.autocorrectProfile.totalCorrectionsApplied)")
                }
                .padding(.vertical, 4)

                HStack {
                    Text("Stored locally at Application Support/Orra/autocorrect-profile.json (0600)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Learned Profile", role: .destructive) {
                        confirmReset = true
                    }
                    .controlSize(.small)
                    .confirmationDialog(
                        "Reset all learned vocabulary, typo patterns, and word pairs?",
                        isPresented: $confirmReset
                    ) {
                        Button("Reset Profile", role: .destructive) {
                            controller.resetAutocorrectProfile()
                        }
                    }
                }
            }

            SearchableSection("Learned Typo Patterns") {
                if topPatterns.isEmpty {
                    Text("None yet. When you backspace a mistyped word and retype the fix twice, Orra learns your habit automatically.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(topPatterns, id: \.typo) { item in
                        HStack {
                            Text(item.typo)
                                .font(.body.monospaced())
                                .foregroundStyle(.secondary)
                            Image(systemName: "arrow.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Text(item.entry.correction)
                                .font(.body.weight(.medium))
                            Spacer()
                            Text(item.entry.count >= AutocorrectEngine.minPersonalPatternApplyCount ? "Active (\(item.entry.count)x)" : "Learning (1x)")
                                .font(.caption)
                                .foregroundStyle(item.entry.count >= AutocorrectEngine.minPersonalPatternApplyCount ? .green : .secondary)
                            Button {
                                controller.removeLearnedTypoPattern(item.typo)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            SearchableSection("Protected Personal Vocabulary") {
                if topVocabulary.isEmpty {
                    Text("Words you type regularly (like names, project terms, and preferred casing) appear here and are protected from unwanted corrections.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(topVocabulary, id: \.key) { item in
                        HStack {
                            Text(item.entry.preferredCasing)
                            Spacer()
                            Text("\(item.entry.count)x")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button {
                                controller.removeLearnedWord(item.key)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .textFieldStyle(.roundedBorder)
        .padding()
    }
}

private extension OrraSettings {
    var autocompleteModelName: String {
        customModels.first { $0.id == autocomplete.model }?.name ?? autocomplete.model
    }
}

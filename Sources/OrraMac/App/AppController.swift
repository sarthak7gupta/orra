import AppKit
import AVFoundation
import Foundation
import OrraCore
import Speech
import SwiftUI

public enum SystemSettingsPane: String {
    case microphone = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    case speechRecognition = "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
    case accessibility = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case inputMonitoring = "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    case keyboard = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
}

@MainActor
@Observable
public final class AppController {
    public var settings: OrraSettings
    public var history: [HistoryEntry]
    public var inputDevices: [AudioInputDevice] = []

    public var isRecording = false
    public var isProcessing = false
    public var statusText = "Ready"
    public var lastError: String?
    public var accessibilityGranted = false
    public var inputMonitoringGranted = false
    public var hotkeyActive = false
    public var microphoneStatus: AVAuthorizationStatus = .notDetermined
    public var speechRecognitionStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    public var launchAtLoginEnabled = false
    public var modelDownloadProgress: [ManagedModel: Double] = [:]
    public var downloadedModels: Set<ManagedModel> = []

    private let store = SettingsStore()
    private let keychain = KeychainStore()
    public let modelManager = LocalModelManager()
    private var modelTasks: [ManagedModel: Task<Void, Never>] = [:]
    var modelMessages: [ManagedModel: String] = [:]
    private let recorder = AudioRecorder()
    private let ducker = AudioDuckingController()
    private let processor = DictationProcessor()
    private let pill = FloatingPillController()
    private let hotkeyMonitor = GlobalHotkeyMonitor()
    private let autocomplete: AutocompleteCoordinator

    private var processingTask: Task<Void, Never>?
    private var processingGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    public init() {
        let loaded = store.loadSettings()
        self.settings = loaded
        self.history = store.loadHistory()
        self.autocomplete = AutocompleteCoordinator(keychain: keychain)
        hotkeyMonitor.setTriggerKey(loaded.triggerKey)

        autocomplete.settingsProvider = { [weak self] in
            self?.settings ?? OrraSettings()
        }
        autocomplete.isDictatingProvider = { [weak self] in
            guard let self else { return false }
            return self.isRecording || self.isProcessing
        }

        recorder.setOnLevelUpdate { [weak self] level in
            Task { @MainActor in
                self?.pill.updateLevel(level)
            }
        }
        recorder.onDeviceConfigurationChanged = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.ducker.restore()
                self.isRecording = false
                self.hotkeyMonitor.syncIdle()
                self.refreshDevices()
                self.statusText = "Ready"
                self.pill.show(state: .notice("Audio device changed — recording stopped"))
            }
        }

        hotkeyMonitor.onAction = { [weak self] action in
            self?.handleGestureAction(action)
        }
        hotkeyMonitor.onTypingEvent = { [weak self] event in
            self?.autocomplete.handleKeyDown(event) ?? false
        }
        hotkeyMonitor.onPointerEvent = { [weak self] in
            self?.autocomplete.dismissIfActive()
        }

        installSystemObservers()
        refreshDevices()
        refreshPermissions()
        refreshDownloadedModels()
        launchAtLoginEnabled = LaunchAtLoginController.isEnabled
        startHotkeyMonitorIfPossible()
    }

    // MARK: - System Observers (Registered Independently of Event Tap)

    private func installSystemObservers() {
        let sleepObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelEverything() }
        }
        let resignObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelEverything() }
        }
        let lockObs = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.cancelEverything() }
        }
        let activeObs = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
                self?.refreshDownloadedModels()
                self?.launchAtLoginEnabled = LaunchAtLoginController.isEnabled
                self?.startHotkeyMonitorIfPossible()
            }
        }
        let terminateObs = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ducker.restore()
            }
        }
        let appSwitchObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.autocomplete.dismiss()
            }
        }
        observers = [sleepObs, resignObs, lockObs, activeObs, terminateObs, appSwitchObs]
    }

    // MARK: - Permissions & Hardware

    public func refreshDevices() {
        inputDevices = AudioRecorder.listInputDevices()
        // If previously preferred mic was unplugged, keep selection clean.
        if !settings.preferredMicUID.isEmpty,
           !inputDevices.contains(where: { $0.id == settings.preferredMicUID }) {
            settings.preferredMicUID = ""
            persistSettings()
        }
    }

    public func refreshPermissions() {
        accessibilityGranted = AccessibilityBridge.isTrusted(prompt: false)
        inputMonitoringGranted = GlobalHotkeyMonitor.hasInputMonitoringAccess()
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        speechRecognitionStatus = AppleSpeechSTTProvider.authorizationStatus()
    }

    public func requestSpeechRecognitionAccess() {
        let status = AppleSpeechSTTProvider.authorizationStatus()
        switch status {
        case .notDetermined:
            Task { @MainActor [weak self] in
                _ = await AppleSpeechSTTProvider.requestAuthorization()
                self?.refreshPermissions()
            }
        case .denied, .restricted:
            openSystemSettings(.speechRecognition)
        case .authorized:
            refreshPermissions()
        @unknown default:
            openSystemSettings(.speechRecognition)
        }
    }

    // MARK: - Local Model Manager

    func refreshDownloadedModels() {
        downloadedModels = Set(ManagedModel.all.filter(modelManager.installed))
    }

    func installModel(_ model: ManagedModel) {
        guard modelTasks[model] == nil else { return }
        modelMessages[model] = nil
        modelDownloadProgress[model] = 0
        let manager = modelManager
        let token = UUID()
        downloadTokens[model] = token
        modelTasks[model] = Task { [weak self] in
            guard let self else { return }
            defer {
                downloadTokens[model] = nil
                modelTasks[model] = nil
                modelDownloadProgress[model] = nil
                refreshDownloadedModels()
            }
            do {
                let changed = try await manager.install(model) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.downloadTokens[model] == token else { return }
                        self.modelDownloadProgress[model] = value
                    }
                }
                modelMessages[model] = changed ? "Installed and verified" : "Up to date"
            } catch {
                modelMessages[model] = Task.isCancelled ? "Cancelled" : error.localizedDescription
            }
        }
    }

    private var downloadTokens: [ManagedModel: UUID] = [:]

    func cancelInstall(_ model: ManagedModel) {
        modelTasks[model]?.cancel()
    }

    func deleteModel(_ model: ManagedModel) {
        guard modelTasks[model] == nil, !isProcessing, !isRecording else { return }
        do {
            autocomplete.dismiss()
            try modelManager.remove(model)
            if settings.sttProvider == .parakeet && model == .parakeet ||
                settings.sttProvider == .localWhisper && settings.sttModel == model.id {
                settings.sttProvider = .appleSpeech
                settings.sttModel = STTProviderKind.appleSpeech.defaultModel
            }
            if settings.llmProvider == .managed && settings.llmModel == model.id {
                settings.llmProvider = .none
                settings.llmModel = ""
            }
            if settings.autocomplete.provider == .managed && settings.autocomplete.model == model.id {
                settings.autocomplete.enabled = false
                settings.autocomplete.model = LLMProviderKind.managed.defaultModel
            }
            persistSettings()
            modelMessages[model] = nil
            refreshDownloadedModels()
        } catch {
            modelMessages[model] = error.localizedDescription
        }
    }

    public func requestMicrophoneAccess() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshPermissions()
                }
            }
        case .denied, .restricted:
            openSystemSettings(.microphone)
        case .authorized:
            refreshPermissions()
        @unknown default:
            openSystemSettings(.microphone)
        }
    }

    public func promptAccessibilityAccess() {
        _ = AccessibilityBridge.isTrusted(prompt: true)
        openSystemSettings(.accessibility)
        refreshPermissions()
        startHotkeyMonitorIfPossible()
    }

    public func promptInputMonitoringAccess() {
        _ = GlobalHotkeyMonitor.requestInputMonitoringAccess()
        openSystemSettings(.inputMonitoring)
        refreshPermissions()
        startHotkeyMonitorIfPossible()
    }

    public func openSystemSettings(_ pane: SystemSettingsPane) {
        guard let url = URL(string: pane.rawValue) else { return }
        NSWorkspace.shared.open(url)
    }

    public func startHotkeyMonitorIfPossible() {
        hotkeyActive = hotkeyMonitor.start()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginController.setEnabled(enabled)
            launchAtLoginEnabled = LaunchAtLoginController.isEnabled
            lastError = nil
        } catch {
            launchAtLoginEnabled = LaunchAtLoginController.isEnabled
            lastError = "Launch at Login requires running from Orra.app: \(error.localizedDescription)"
        }
    }

    // MARK: - Settings & Keychain

    public func persistSettings() {
        hotkeyMonitor.setTriggerKey(settings.triggerKey)
        if !settings.autocomplete.enabled {
            autocomplete.dismiss()
        }
        store.saveSettings(settings)
    }

    public func apiKey(forAccount account: String) -> String {
        guard !account.isEmpty else { return "" }
        return keychain.readSecret(forKey: account) ?? ""
    }

    @discardableResult
    public func saveAPIKey(_ value: String, forAccount account: String) -> Bool {
        guard !account.isEmpty else { return false }
        do {
            try keychain.save(secret: value, forKey: account)
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: - Recording Lifecycle

    public func toggleManualRecording() {
        if isRecording {
            hotkeyMonitor.syncIdle()
            stopAndTranscribe()
        } else {
            if startRecording(handsFree: true) {
                hotkeyMonitor.enterManualHandsFree()
            }
        }
    }

    public func cancelEverything() {
        processingGeneration &+= 1
        processingTask?.cancel()
        processingTask = nil
        isProcessing = false
        autocomplete.dismiss()
        recorder.cancel()
        ducker.restore()
        isRecording = false
        hotkeyMonitor.syncIdle()
        statusText = "Ready"
        pill.hide()
    }

    private func handleGestureAction(_ action: TalkGestureAction) {
        switch action {
        case .none:
            break
        case .startRecording(let handsFree):
            if !startRecording(handsFree: handsFree) {
                hotkeyMonitor.syncIdle()
            }
        case .restartRecording:
            recorder.cancel()
            ducker.restore()
            isRecording = false
            if !startRecording(handsFree: false) {
                hotkeyMonitor.syncIdle()
            }
        case .lockHandsFree:
            guard isRecording else {
                hotkeyMonitor.syncIdle()
                return
            }
            pill.show(state: .listening(handsFree: true))
            statusText = "Listening (Hands-Free)"
        case .stopAndTranscribe:
            stopAndTranscribe()
        case .cancelRecording:
            cancelEverything()
        }
    }

    @discardableResult
    private func startRecording(handsFree: Bool) -> Bool {
        guard !isRecording else { return false }
        if isProcessing {
            pill.show(state: .notice("Still finishing previous dictation…"))
            return false
        }

        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneStatus = micStatus
        switch micStatus {
        case .notDetermined:
            requestMicrophoneAccess()
            return false
        case .denied, .restricted:
            let msg = "Microphone access denied — enable in System Settings."
            lastError = msg
            statusText = "Mic denied"
            pill.show(state: .error(msg))
            return false
        case .authorized:
            break
        @unknown default:
            return false
        }

        // Pre-check Speech Recognition permission before recording when Apple Speech is selected.
        if settings.sttProvider == .appleSpeech {
            let speechStatus = AppleSpeechSTTProvider.authorizationStatus()
            speechRecognitionStatus = speechStatus
            if speechStatus != .authorized {
                let msg = "Enable Speech Recognition in Providers & Mic for Apple Speech."
                lastError = msg
                statusText = "Speech denied"
                pill.show(state: .error(msg))
                return false
            }
        }

        do {
            autocomplete.dismiss()
            try recorder.start(
                preferredDeviceUID: settings.preferredMicUID,
                avoidBluetoothHFP: settings.avoidBluetoothHFP
            )
            if settings.autoDuckAudio {
                ducker.duck()
            }
            isRecording = true
            lastError = nil
            statusText = handsFree ? "Listening (Hands-Free)" : "Listening"
            pill.show(state: .listening(handsFree: handsFree))
            return true
        } catch {
            ducker.restore()
            lastError = error.localizedDescription
            statusText = "Mic error"
            pill.show(state: .error(error.localizedDescription))
            return false
        }
    }

    private func stopAndTranscribe() {
        guard isRecording else { return }
        isRecording = false
        ducker.restore()

        let captured: AudioCaptureResult
        do {
            captured = try recorder.stop()
        } catch {
            statusText = "Ready"
            pill.hide()
            return
        }

        // Ignore accidental ultra-short clicks (< 0.15s).
        guard captured.durationSeconds >= 0.15 else {
            statusText = "Ready"
            pill.hide()
            return
        }

        let currentSettings = settings
        let target = AccessibilityBridge.captureFrontmostTarget()
        let isExcludedApp = AppContextResolver.isExcluded(
            bundleID: target.bundleID,
            userExcluded: currentSettings.excludedBundleIDs
        )
        let effectiveStyle = AppContextResolver.resolveStyle(
            defaultStyle: currentSettings.style,
            appAwareEnabled: currentSettings.appAwareStylesEnabled,
            customRules: currentSettings.appStyleRules,
            bundleID: target.bundleID,
            appName: target.appName
        )

        // Never inspect AX selection or screen context on excluded apps (e.g., 1Password, Keychain).
        let canUseCommandMode = !isExcludedApp
            && !currentSettings.wakePhrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && currentSettings.llmProvider != .none
            && effectiveStyle != .raw
        let selectedText = canUseCommandMode ? AccessibilityBridge.readSelectedText(expectedPID: target.pid) : nil

        let screenContext: String? = (currentSettings.includeScreenContext && !isExcludedApp && effectiveStyle != .raw)
            ? AccessibilityBridge.readScreenContext(targetPID: target.pid)
            : nil

        let dictationContext = DictationContext(
            appName: target.appName,
            bundleID: target.bundleID,
            selectedText: selectedText,
            screenContext: screenContext
        )

        isProcessing = true
        statusText = "Transcribing…"
        pill.show(state: .transcribing)

        let keychain = self.keychain
        let processor = self.processor
        let modelManager = self.modelManager

        processingTask?.cancel()
        processingGeneration &+= 1
        let activeGeneration = processingGeneration

        processingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.processingGeneration == activeGeneration {
                    self.isProcessing = false
                    self.processingTask = nil
                }
            }

            do {
                let stt = try ProviderFactory.makeSTT(
                    settings: currentSettings,
                    secrets: keychain,
                    modelManager: modelManager
                )

                let result = try await processor.process(
                    audio: captured,
                    settings: currentSettings,
                    stt: stt,
                    resolveLLM: {
                        try ProviderFactory.makeLLM(settings: currentSettings, secrets: keychain)
                    },
                    context: dictationContext,
                    onStage: { [weak self] stage in
                        Task { @MainActor in
                            guard let self,
                                  self.processingGeneration == activeGeneration,
                                  self.isProcessing else { return }
                            switch stage {
                            case .transcribing:
                                self.statusText = "Transcribing…"
                                self.pill.show(state: .transcribing)
                            case .polishing:
                                self.statusText = "Polishing…"
                                self.pill.show(state: .polishing)
                            }
                        }
                    }
                )

                guard !Task.isCancelled, self.processingGeneration == activeGeneration else { return }

                self.statusText = "Ready"
                self.lastError = nil

                guard !result.finalText.isEmpty || result.shouldPressEnter else {
                    self.pill.hide()
                    return
                }

                let outcome = AccessibilityBridge.insertText(
                    result.finalText,
                    pressEnter: result.shouldPressEnter,
                    preserveClipboard: currentSettings.preserveClipboard,
                    expectedTargetPID: target.pid,
                    expectedBundleID: target.bundleID
                )

                switch outcome {
                case .pasted, .nothingToInsert:
                    self.pill.hide()
                case .copiedOnly(let reason):
                    self.pill.show(state: .notice(reason))
                }

                let entry = HistoryEntry(
                    rawText: result.rawTranscript,
                    finalText: result.finalText,
                    style: effectiveStyle,
                    durationSeconds: result.durationSeconds,
                    wasCommandMode: result.wasCommandMode
                )
                self.history.insert(entry, at: 0)
                if self.history.count > SettingsStore.maxHistoryEntries {
                    self.history = Array(self.history.prefix(SettingsStore.maxHistoryEntries))
                }
                self.store.saveHistory(self.history)
            } catch is CancellationError {
                guard self.processingGeneration == activeGeneration else { return }
                self.statusText = "Ready"
                self.pill.hide()
            } catch {
                guard !Task.isCancelled, self.processingGeneration == activeGeneration else { return }
                self.lastError = error.localizedDescription
                self.statusText = "Error"
                self.pill.show(state: .error(error.localizedDescription))
            }
        }
    }

    // MARK: - Stats

    public var wordsThisWeek: Int {
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        return history
            .filter { $0.timestamp >= weekAgo }
            .reduce(0) { $0 + $1.wordCount }
    }

    public var averageWPM: Int {
        let totalWords = history.reduce(0) { $0 + $1.wordCount }
        let totalSeconds = history.reduce(0.0) { $0 + $1.durationSeconds }
        guard totalSeconds > 1 else { return 0 }
        return Int((Double(totalWords) / totalSeconds) * 60.0)
    }

    public var estimatedMinutesSaved: Int {
        let totalWords = history.reduce(0) { $0 + $1.wordCount }
        let typingMinutes = Double(totalWords) / 45.0
        let speakingMinutes = history.reduce(0.0) { $0 + $1.durationSeconds } / 60.0
        return max(0, Int((typingMinutes - speakingMinutes).rounded()))
    }

    public func clearHistory() {
        history.removeAll()
        if !store.saveHistory(history) {
            lastError = "Failed to clear history on disk."
        }
    }
}

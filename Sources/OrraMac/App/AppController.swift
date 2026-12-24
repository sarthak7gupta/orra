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
    case screenRecording = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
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
    private var activity: String?
    private var checkedModels = Set<ModelProbe>()
    private var checkTask: Task<Void, Never>?
    private var modelErrors: [ModelProbe: String] = [:]
    private var currentChecks = Set<ModelProbe>()
    private var canUseAppleSpeech = false
    private var installations: [ManagedModel: [Date]] = [:]

    var checkingModels: Bool { checkTask != nil }
    var usesExternalModels: Bool { !settings.localOnly && settings.requiredModels.keys.contains(where: \.needsConsent) }

    var setupIssues: [String] {
        guard !settings.paused else { return [] }
        var issues: [String] = []
        for (probe, feature) in settings.requiredModels {
            if let error = modelErrors[probe] {
                issues.append("\(feature) — \(error)")
            } else if !checkedModels.contains(probe) && !checkingModels {
                issues.append("\(feature) — Test the selected model.")
            }
        }
        issues.sort()
        if microphoneStatus != .authorized { issues.append("Allow microphone access.") }
        if !accessibilityGranted { issues.append("Allow Accessibility for text insertion.") }
        if !inputMonitoringGranted { issues.append("Allow Input Monitoring for the global shortcut.") }
        if inputMonitoringGranted && !hotkeyActive {
            issues.append("The shortcut listener is inactive. Quit and reopen Orra.")
        } else if settings.autocomplete.enabled && !activeKeyboardTap {
            issues.append("Autocomplete requires an active keyboard listener.")
        }
        return issues
    }

    public var statusText: String {
        if settings.paused { return settings.pausedUntil.map { "Paused until \(Self.time($0))" } ?? "Paused" }
        if let activity { return activity }
        if checkingModels { return "Checking models…" }
        if !setupIssues.isEmpty { return "Setup required" }
        return lastError == nil ? "Ready" : "Error"
    }
    private var activeKeyboardTap = false
    public var lastError: String?
    public var accessibilityGranted = false
    public var inputMonitoringGranted = false
    public var hotkeyActive = false
    public var microphoneStatus: AVAuthorizationStatus = .notDetermined
    public var speechRecognitionStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    public var launchAtLoginEnabled = false
    public var modelDownloadProgress: [ManagedModel: ModelInstallProgress] = [:]
    public var downloadedModels: Set<ManagedModel> = []
    public var autocorrectProfile: PersonalTypingProfile = PersonalTypingProfile()
    public var tabWordsAccepted: Int = 0
    public var tabCharactersSaved: Int = 0

    private static let tabWordsAcceptedKey = "orra.stats.tabWordsAccepted"
    private static let tabCharactersSavedKey = "orra.stats.tabCharactersSaved"

    private let store = SettingsStore()
    private let keychain = KeychainStore()
    public let modelManager = LocalModelManager()
    private var modelTasks: [ManagedModel: Task<Void, Never>] = [:]
    var modelMessages: [ManagedModel: String] = [:]
    private let recorder = AudioRecorder()
    private let ducker = AudioDuckingController()
    private let processor = DictationProcessor()
    private let pill = FloatingPillController()
    let permissionPanel = PermissionPanel()
    private let hotkeyMonitor = GlobalHotkeyMonitor()
    private let autocomplete: AutocompleteCoordinator
    private let autocorrect = AutocorrectCoordinator()

    private var processingTask: Task<Void, Never>?
    private var processingGeneration: UInt64 = 0
    private var editMenuOpen = false
    private let editMenuTarget = EditMenuTarget()
    private var silenceChunker = SilenceChunker()
    private var recordingTarget = TargetAppContext(pid: nil, appName: nil)
    private var streamingSessionActive = false
    private var streamingGeneration: UInt64 = 0
    private var streamingQueueTail: Task<Void, Never>?
    private var streamingInsertionFailure: String?
    private var streamingInsertedCount = 0
    private var streamingCombinedRaw: [String] = []
    private var streamingCombinedFinal: [String] = []
    private var streamingTotalDuration: Double = 0
    private var observers: [NSObjectProtocol] = []
    private var pauseEnd: DispatchWorkItem?

    public init() {
        // Before any model check or dictation can create a new one.
        InferenceTempFiles.removeAbandoned()
        modelManager.terminateOrphanedServer()
        modelManager.removeAbandonedDownloads()
        var loaded = store.loadSettings()
        loaded.endFinishedPauses()
        self.settings = loaded
        modelManager.setCustomModels(loaded.customModels)
        self.history = store.loadHistory()
        self.autocomplete = AutocompleteCoordinator(keychain: keychain)
        self.autocorrectProfile = autocorrect.profile
        self.tabWordsAccepted = UserDefaults.standard.integer(forKey: Self.tabWordsAcceptedKey)
        self.tabCharactersSaved = UserDefaults.standard.integer(forKey: Self.tabCharactersSavedKey)
        hotkeyMonitor.setTriggerKey(loaded.triggerKey)

        autocomplete.onSuggestionAccepted = { [weak self] chunk in
            guard let self else { return }
            self.tabWordsAccepted += 1
            self.tabCharactersSaved += chunk.count
            UserDefaults.standard.set(self.tabWordsAccepted, forKey: Self.tabWordsAcceptedKey)
            UserDefaults.standard.set(self.tabCharactersSaved, forKey: Self.tabCharactersSavedKey)
        }

        autocomplete.settingsProvider = { [weak self] in
            self?.settings ?? OrraSettings()
        }
        autocomplete.isDictatingProvider = { [weak self] in
            guard let self else { return false }
            return self.isRecording || self.isProcessing
        }

        autocorrect.settingsProvider = { [weak self] in
            self?.settings ?? OrraSettings()
        }
        autocorrect.isDictatingProvider = { [weak self] in
            guard let self else { return false }
            return self.isRecording || self.isProcessing
        }
        autocorrect.onProfileUpdated = { [weak self] updated in
            self?.autocorrectProfile = updated
        }

        recorder.setOnLevelUpdate { [weak self] level in
            Task { @MainActor in
                guard let self else { return }
                self.pill.updateLevel(level)
                if self.isRecording,
                   self.streamingSessionActive,
                   self.silenceChunker.ingest(
                       level: level,
                       at: ProcessInfo.processInfo.systemUptime,
                       bufferedSamples: self.recorder.currentSampleCount
                   ),
                   let chunk = self.recorder.drainCurrentChunk() {
                    self.enqueueStreamingChunk(chunk, isFinal: false)
                }
            }
        }
        recorder.onDeviceConfigurationChanged = { [weak self] in
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                self.ducker.restore()
                self.isRecording = false
                self.hotkeyMonitor.syncIdle()
                self.refreshDevices()
                self.activity = nil
                self.pill.show(state: .notice("Audio device changed — recording stopped"))
            }
        }

        hotkeyMonitor.onAction = { [weak self] action in
            self?.handleGestureAction(action)
        }
        hotkeyMonitor.onTypingEvent = { [weak self] event in
            // Keys pressed in the edit menu are not typing.
            guard let self, !self.editMenuOpen else { return false }
            if self.autocomplete.handleKeyDown(event) {
                self.autocorrect.resetBuffer()
                return true
            }
            return self.autocorrect.handleKeyDown(event)
        }
        hotkeyMonitor.onEditShortcut = { [weak self] in self?.showEditMenu() }
        hotkeyMonitor.onPointerEvent = { [weak self] in
            self?.autocomplete.dismissIfActive()
            self?.autocorrect.resetBuffer()
        }

        installSystemObservers()
        refreshDevices()
        refreshDownloadedModels()
        refreshPermissions()
        launchAtLoginEnabled = LaunchAtLoginController.isEnabled
        startHotkeyMonitorIfPossible()
        schedulePauseEnd()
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
                self?.autocorrect.flushIfNeeded()
            }
        }
        let appSwitchObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.autocomplete.dismiss()
                self?.autocorrect.resetBuffer()
                if NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.systempreferences" {
                    self?.permissionPanel.dismiss()
                }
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

    public func relaunchApp() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasSuffix(".app") else { return }
        ducker.restore()
        autocorrect.flushIfNeeded()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.4; /usr/bin/open -n \"$1\"", "_", bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    public func refreshPermissions() {
        accessibilityGranted = AccessibilityBridge.isTrusted(prompt: false)
        inputMonitoringGranted = GlobalHotkeyMonitor.hasInputMonitoringAccess()
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        speechRecognitionStatus = AppleSpeechSTTProvider.authorizationStatus()
        checkModels()
    }

    /// Never send a test to an external provider without a click on Test Models.
    func checkModels(manual: Bool = false, invalidate: Bool = false) {
        guard !settings.paused else { return }
        let probes = Set(settings.requiredModels.keys)
        let authorized = speechRecognitionStatus == .authorized
        var latest: [ManagedModel: [Date]] = [:]
        for model in probes.compactMap(\.managed) {
            latest[model] = modelManager.installationDates(model)
        }
        guard manual || invalidate || probes != currentChecks || authorized != canUseAppleSpeech || latest != installations else { return }
        checkedModels = checkedModels.filter { probe in
            guard let model = probe.managed else { return true }
            return latest[model] != nil && latest[model] == installations[model]
        }
        installations = latest
        currentChecks = probes
        canUseAppleSpeech = authorized
        checkTask?.cancel()
        checkTask = nil
        if manual || invalidate {
            checkedModels.removeAll()
        } else {
            checkedModels.formIntersection(probes)
        }
        modelErrors.removeAll()
        let available = Set(latest.keys)
        var pending: [ModelProbe] = []
        for probe in probes {
            if settings.localOnly && !probe.staysOnMac {
                modelErrors[probe] = "Blocked by Local Only. Choose an on-device model."
            } else if case .speech(.appleSpeech, _, _, let languages) = probe, !authorized || !AppleSpeechSTTProvider.supportsOnDevice(languages: languages) {
                modelErrors[probe] = authorized ? "On-device speech unavailable. Check the language in Styles." : "Allow Speech Recognition."
            } else if let issue = probe.configurationIssue(available: available, secrets: keychain) {
                modelErrors[probe] = issue
            } else if !checkedModels.contains(probe), manual || !probe.needsConsent {
                pending.append(probe)
            }
        }
        checkedModels.subtract(modelErrors.keys)
        guard !pending.isEmpty else { return }
        checkTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { checkTask = nil } }
            for probe in pending {
                do {
                    try Task.checkCancellation()
                    try await probe.run(localOnly: settings.localOnly, secrets: keychain, manager: modelManager)
                    try Task.checkCancellation()
                    checkedModels.insert(probe)
                } catch {
                    guard !Task.isCancelled else { return }
                    modelErrors[probe] = error.localizedDescription
                }
            }
            if manual && modelErrors.isEmpty { lastError = nil }
        }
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
        downloadedModels = Set((ManagedModel.all + settings.customModels.map(\.managed)).filter(modelManager.installed))
        checkModels()
    }

    /// Adds a file from another app to the list and fetches the engine it needs.
    func addModel(_ file: URL, name: String?) throws -> CustomModel {
        if let existing = settings.customModels.first(where: { $0.path == file.path }) { return existing }
        let model = try CustomModel(file: file, name: name)
        settings.customModels.append(model)
        modelManager.setCustomModels(settings.customModels)
        persistSettings()
        refreshDownloadedModels()
        if !modelManager.hasEngine(model.managed) { installModel(model.managed) }
        return model
    }

    func installModel(_ model: ManagedModel) {
        guard modelTasks[model] == nil else { return }
        modelMessages[model] = nil
        modelDownloadProgress[model] = .checking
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
                let changed = try await manager.installWithProgress(model) { [weak self] value in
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
            if model.isCustom {
                settings.customModels.removeAll { $0.managed == model }
                modelManager.setCustomModels(settings.customModels)
            }
            try modelManager.remove(model)
            if settings.sttProvider == .parakeet && model == .parakeet ||
                settings.sttProvider == .localWhisper && settings.sttModel == model.id {
                settings.sttProvider = .appleSpeech
                settings.sttModel = STTProviderKind.appleSpeech.defaultModel
            }
            if settings.llmProvider == .managed && settings.llmModel == model.id {
                settings.cleanupUsesAutocompleteModel = false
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
        permissionPanel.dismiss()
        guard NSWorkspace.shared.open(url) else {
            lastError = "Could not open System Settings."
            return
        }
        switch pane {
        case .accessibility: permissionPanel.show(title: "Accessibility")
        case .inputMonitoring: permissionPanel.show(title: "Input Monitoring")
        default: break
        }
    }

    public func startHotkeyMonitorIfPossible() {
        guard !settings.paused else { return }
        hotkeyActive = hotkeyMonitor.start()
        activeKeyboardTap = hotkeyMonitor.isActiveTap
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

    /// Turning Visual Context on from any surface asks for Screen Recording at that moment.
    public func setVisualContext(_ enabled: Bool) {
        settings.autocomplete.visualContextEnabled = enabled
        persistSettings()
        if enabled, !CGPreflightScreenCaptureAccess(), !CGRequestScreenCaptureAccess() {
            openSystemSettings(.screenRecording)
        }
    }

    /// While paused the event tap is gone, so Orra receives no keystrokes at all.
    func setPaused(_ paused: Bool, until end: Date? = nil) {
        guard paused != settings.paused else { return }
        settings.paused = paused
        settings.pausedUntil = paused ? end : nil
        schedulePauseEnd()
        if paused {
            cancelEverything()
            checkTask?.cancel()
            checkTask = nil
            hotkeyMonitor.stop()
            hotkeyActive = false
            activeKeyboardTap = false
            Task {
                await LlamaServerClient.shared.shutdown()
                await LlamaServerClient.custom.shutdown()
            }
        }
        persistSettings()
        guard !paused else { return }
        startHotkeyMonitorIfPossible()
        checkModels(invalidate: true)
    }

    private func schedulePauseEnd() {
        pauseEnd?.cancel()
        pauseEnd = nil
        guard settings.paused, let end = settings.pausedUntil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.setPaused(false) }
        }
        pauseEnd = work
        // Wall-clock time, so time spent asleep counts.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, end.timeIntervalSinceNow), execute: work)
    }

    /// Turns every feature off in one app. A nil end resumes it.
    func pause(app bundleID: String, until end: Date?) {
        settings.endFinishedPauses()
        settings.appPauses[bundleID] = end
        if end != nil, isRecording || isProcessing, recordingTarget.bundleID == bundleID {
            cancelEverything()
        }
        autocorrect.resetBuffer()
        persistSettings()
    }

    /// "3:15 PM", or "tomorrow at 6:00 AM".
    static func time(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? time : "tomorrow at \(time)"
    }

    private func isPausedInFrontApp() -> Bool {
        let target = AccessibilityBridge.captureFrontmostTarget()
        guard let end = settings.pauseEnd(in: target.bundleID) else { return false }
        pill.show(state: .notice("Paused in \(target.appName ?? "this app") until \(Self.time(end))"))
        return true
    }

    func setLocalOnly(_ localOnly: Bool) {
        guard localOnly != settings.localOnly else { return }
        // Work already under way was started with the old setting.
        if localOnly, isRecording || isProcessing, settings.requiredModels.keys.contains(where: { !$0.staysOnMac }) {
            cancelEverything()
        }
        settings.localOnly = localOnly
        persistSettings()
        checkModels(invalidate: true)
    }

    public func persistSettings() {
        settings.syncCleanupModel()
        hotkeyMonitor.setTriggerKey(settings.triggerKey)
        if !settings.dictationEnabled && isRecording {
            cancelEverything()
        }
        autocomplete.dismiss()
        if !settings.requiredModels.keys.contains(where: { $0.managed == .qwen35Base }) {
            Task { await LlamaServerClient.shared.shutdown() }
        }
        if !settings.requiredModels.keys.contains(where: { $0.managed?.isCustom == true && $0.managed?.isSpeech == false }) {
            Task { await LlamaServerClient.custom.shutdown() }
        }
        if !settings.autocorrect.enabled {
            autocorrect.resetBuffer()
        }
        checkModels()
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
            checkModels(invalidate: true)
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    public func resetAutocorrectProfile() {
        autocorrect.resetProfile()
    }

    public func removeLearnedTypoPattern(_ typo: String) {
        autocorrect.removeLearnedPattern(typo)
    }

    public func removeLearnedWord(_ word: String) {
        autocorrect.removeLearnedWord(word)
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
        streamingSessionActive = false
        streamingGeneration &+= 1
        streamingQueueTail?.cancel()
        streamingQueueTail = nil
        silenceChunker.reset()
        isProcessing = false
        autocomplete.dismiss()
        autocorrect.resetBuffer()
        recorder.cancel()
        ducker.restore()
        isRecording = false
        hotkeyMonitor.syncIdle()
        activity = nil
        pill.hide()
    }

    private func handleGestureAction(_ action: TalkGestureAction) {
        switch action {
        case .none:
            break
        case .startRecording(let handsFree):
            guard settings.dictationEnabled else {
                hotkeyMonitor.syncIdle()
                return
            }
            if !startRecording(handsFree: handsFree) {
                hotkeyMonitor.syncIdle()
            }
        case .restartRecording:
            guard settings.dictationEnabled else {
                hotkeyMonitor.syncIdle()
                return
            }
            recorder.cancel()
            ducker.restore()
            isRecording = false
            if !startRecording(handsFree: false) {
                hotkeyMonitor.syncIdle()
            }
        case .lockHandsFree:
            guard settings.dictationEnabled, isRecording else {
                hotkeyMonitor.syncIdle()
                return
            }
            showListeningPill(handsFree: true)
            activity = "Listening (Hands-Free)"
        case .stopAndTranscribe:
            stopAndTranscribe()
        case .cancelRecording:
            cancelEverything()
        }
    }

    private static func style(for target: TargetAppContext, _ settings: OrraSettings) -> DictationStyle {
        AppContextResolver.resolveStyle(
            defaultStyle: settings.style,
            appAwareEnabled: settings.appAwareStylesEnabled,
            customRules: settings.appStyleRules,
            bundleID: target.bundleID,
            appName: target.appName
        )
    }

    private func showListeningPill(handsFree: Bool) {
        let style = Self.style(for: recordingTarget, settings)
        pill.show(state: .listening(
            handsFree: handsFree,
            stopKeyLabel: settings.triggerKey.shortName,
            style: style.displayName,
            needsProvider: style != .raw && !canCleanUp
        ))
    }

    @discardableResult
    private func startRecording(handsFree: Bool) -> Bool {
        guard !isRecording, !settings.paused, !isPausedInFrontApp() else { return false }
        // Say so before the user speaks, not after.
        if settings.localOnly, !settings.sttProvider.staysOnMac(model: settings.sttModel, endpoint: settings.sttCustomBaseURL) {
            let msg = OrraError.blockedByLocalOnly(settings.sttProvider.displayName).localizedDescription
            lastError = msg
            pill.show(state: .error(msg))
            return false
        }
        if isProcessing {
            pill.show(state: .notice("Still finishing previous dictation…"))
            return false
        }

        checkModels()
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        microphoneStatus = micStatus
        switch micStatus {
        case .notDetermined:
            requestMicrophoneAccess()
            return false
        case .denied, .restricted:
            let msg = "Microphone access denied — enable in System Settings."
            lastError = msg
            activity = nil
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
            if speechStatus == .notDetermined {
                requestSpeechRecognitionAccess()
                return false
            }
            if speechStatus != .authorized {
                let msg = "Enable Speech Recognition on Home for Apple Speech."
                lastError = msg
                activity = nil
                pill.show(state: .error(msg))
                return false
            }
        }

        do {
            autocomplete.dismiss()
            recordingTarget = AccessibilityBridge.captureFrontmostTarget()
            try recorder.start(
                preferredDeviceUID: settings.preferredMicUID,
                avoidBluetoothHFP: settings.avoidBluetoothHFP
            )
            if settings.autoDuckAudio {
                ducker.duck()
            }
            silenceChunker.reset()
            streamingInsertionFailure = nil
            streamingInsertedCount = 0
            streamingCombinedRaw.removeAll()
            streamingCombinedFinal.removeAll()
            streamingTotalDuration = 0
            if settings.insertionMode == .sentenceBySentence {
                streamingSessionActive = true
                streamingGeneration &+= 1
                streamingQueueTail?.cancel()
                streamingQueueTail = nil
            } else {
                streamingSessionActive = false
            }
            isRecording = true
            lastError = nil
            activity = handsFree ? "Listening (Hands-Free)" : "Listening"
            showListeningPill(handsFree: handsFree)
            return true
        } catch {
            ducker.restore()
            lastError = error.localizedDescription
            activity = nil
            pill.show(state: .error(error.localizedDescription))
            return false
        }
    }

    private func stopAndTranscribe() {
        guard isRecording else { return }
        isRecording = false
        ducker.restore()

        let wasStreaming = streamingSessionActive
        streamingSessionActive = false

        let captured: AudioCaptureResult
        do {
            captured = try recorder.stop()
        } catch {
            if wasStreaming {
                finalizeStreamingSession(tailChunk: nil)
            } else {
                activity = nil
                pill.hide()
            }
            return
        }

        if wasStreaming {
            finalizeStreamingSession(tailChunk: captured.durationSeconds >= 0.15 ? captured : nil)
            return
        }

        // Ignore accidental ultra-short clicks (< 0.15s).
        guard captured.durationSeconds >= 0.15 else {
            activity = nil
            pill.hide()
            return
        }

        let currentSettings = settings
        let target = recordingTarget
        let isExcludedApp = AppContextResolver.isExcluded(
            bundleID: target.bundleID,
            userExcluded: currentSettings.excludedBundleIDs
        )
        let effectiveStyle = Self.style(for: target, currentSettings)

        // Never inspect AX selection or screen context on excluded apps (e.g., 1Password, Keychain).
        let canUseCommandMode = !isExcludedApp
            && currentSettings.editEnabled
            && canEdit
            && effectiveStyle != .raw
        let targetWindow = AccessibilityBridge.focusedWindow(of: target.pid)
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
        activity = "Transcribing…"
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
                    resolveEditor: {
                        try ProviderFactory.makeEditor(settings: currentSettings, secrets: keychain, modelManager: modelManager)
                    },
                    context: dictationContext,
                    onStage: { [weak self] stage in
                        Task { @MainActor in
                            guard let self,
                                  self.processingGeneration == activeGeneration,
                                  self.isProcessing else { return }
                            switch stage {
                            case .transcribing:
                                self.activity = "Transcribing…"
                                self.pill.show(state: .transcribing)
                            case .polishing:
                                self.activity = "Polishing…"
                                self.pill.show(state: .polishing)
                            }
                        }
                    }
                )

                guard !Task.isCancelled, self.processingGeneration == activeGeneration else { return }

                self.activity = nil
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
                    expectedBundleID: target.bundleID,
                    expectedWindow: targetWindow,
                    expectedSelection: result.wasCommandMode ? selectedText : nil
                )

                switch outcome {
                case .pasted, .nothingToInsert:
                    self.pill.hide()
                case .notInserted(let reason):
                    self.pill.show(state: .notice(result.finalText.isEmpty ? reason : "\(reason) — Copy from History"))
                }

                let entry = HistoryEntry(
                    rawText: result.rawTranscript,
                    finalText: result.finalText,
                    style: effectiveStyle,
                    durationSeconds: result.durationSeconds,
                    wasCommandMode: result.wasCommandMode
                )
                self.record(entry)
            } catch is CancellationError {
                guard self.processingGeneration == activeGeneration else { return }
                self.activity = nil
                self.pill.hide()
            } catch {
                guard !Task.isCancelled, self.processingGeneration == activeGeneration else { return }
                self.lastError = error.localizedDescription
                self.activity = nil
                self.pill.show(state: .error(error.localizedDescription))
            }
        }
    }

    // MARK: - Edit Selected Text

    /// Whether any model could do an edit, without reading a key or loading anything.
    var canEdit: Bool {
        modelManager.installed(.qwen35Base) || canCleanUp
    }

    private var canCleanUp: Bool {
        settings.llmProvider != .none
            && (!settings.localOnly || settings.llmProvider.staysOnMac(model: settings.llmModel, endpoint: settings.llmCustomBaseURL))
    }

    func showEditMenu(isRetry: Bool = false) {
        guard !settings.paused, !editMenuOpen, !isRecording, !isPausedInFrontApp() else { return }
        func notice(_ text: String) { pill.show(state: .notice(text)) }
        guard settings.editEnabled else { return notice("Edit Selected Text is off") }
        guard !isProcessing else { return notice("Still finishing the last one…") }
        autocomplete.dismiss()
        let target = AccessibilityBridge.captureFrontmostTarget()
        guard let pid = target.pid, !AppContextResolver.isExcluded(bundleID: target.bundleID, userExcluded: settings.excludedBundleIDs) else {
            return notice("Orra doesn’t read text in this app")
        }
        guard let selected = AccessibilityBridge.readSelectedText(expectedPID: pid),
              selected.contains(where: { !$0.isWhitespace }) else {
            guard isRetry else {
                // Browsers build their accessibility tree only after the first request.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.showEditMenu(isRetry: true) }
                return
            }
            return notice("Select some text first")
        }
        guard canEdit else {
            return pill.show(state: .error(OrraError.commandModeRequiresLLM.localizedDescription))
        }
        guard selected.count <= DictationProcessor.maxSelection else {
            return pill.show(state: .error(OrraError.selectionTooLong.localizedDescription))
        }
        let window = AccessibilityBridge.focusedWindow(of: pid)

        let menu = NSMenu()
        for (index, edit) in TextEdit.allCases.enumerated() {
            let item = NSMenuItem(title: edit.title, action: #selector(EditMenuTarget.choose(_:)), keyEquivalent: "\(index + 1)")
            item.keyEquivalentModifierMask = []
            item.target = editMenuTarget
            item.representedObject = edit
            menu.addItem(item)
        }
        editMenuTarget.chosen = nil
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let point = AccessibilityBridge.selectionEndRect(expectedPID: pid).map { NSPoint(x: $0.maxX, y: top - $0.maxY - 4) }
        editMenuOpen = true
        menu.popUp(positioning: nil, at: point ?? NSEvent.mouseLocation, in: nil)
        editMenuOpen = false
        if let edit = editMenuTarget.chosen {
            run(edit, on: selected, target: target, window: window)
        }
    }

    private func run(_ edit: TextEdit, on selected: String, target: TargetAppContext, window: AXElementBox?) {
        isProcessing = true
        activity = "Editing…"
        lastError = nil
        pill.show(state: .editing)
        let currentSettings = settings
        let keychain = self.keychain
        let modelManager = self.modelManager
        processingTask?.cancel()
        processingGeneration &+= 1
        let generation = processingGeneration

        processingTask = Task { @MainActor [weak self] in
            let result: Result<String, Error>
            do {
                guard let llm = try ProviderFactory.makeEditor(settings: currentSettings, secrets: keychain, modelManager: modelManager) else {
                    throw OrraError.commandModeRequiresLLM
                }
                result = .success(try await DictationProcessor.edit(
                    edit, selectedText: selected, appName: target.appName, llm: llm))
            } catch {
                result = .failure(error)
            }
            // Cancelling or pausing already reset the state for a newer generation.
            guard let self, !Task.isCancelled, self.processingGeneration == generation else { return }
            self.isProcessing = false
            self.processingTask = nil
            self.activity = nil
            switch result {
            case .failure(let error):
                self.lastError = error.localizedDescription
                self.pill.show(state: .error(error.localizedDescription))
            case .success(selected):
                self.pill.show(state: .notice("Nothing to change"))
            case .success(let text):
                let outcome = AccessibilityBridge.insertText(
                    text, pressEnter: false, preserveClipboard: currentSettings.preserveClipboard,
                    expectedTargetPID: target.pid, expectedBundleID: target.bundleID,
                    expectedWindow: window, expectedSelection: selected)
                if case .notInserted(let reason) = outcome {
                    self.pill.show(state: .notice("\(reason) — Copy from History"))
                } else {
                    self.pill.hide()
                }
                self.record(HistoryEntry(rawText: edit.title, finalText: text, style: currentSettings.style,
                                         durationSeconds: 0, wasCommandMode: true))
            }
        }
    }

    private func enqueueStreamingChunk(_ chunk: AudioCaptureResult, isFinal: Bool) {
        let activeStreamGen = streamingGeneration
        let currentSettings = settings
        let target = recordingTarget
        let isExcludedApp = AppContextResolver.isExcluded(
            bundleID: target.bundleID,
            userExcluded: currentSettings.excludedBundleIDs
        )
        let effectiveStyle = Self.style(for: target, currentSettings)
        let dictationContext = DictationContext(
            appName: target.appName,
            bundleID: target.bundleID,
            selectedText: nil,
            screenContext: (currentSettings.includeScreenContext && !isExcludedApp && effectiveStyle != .raw)
                ? AccessibilityBridge.readScreenContext(targetPID: target.pid)
                : nil
        )

        let keychain = self.keychain
        let processor = self.processor
        let modelManager = self.modelManager
        let previousTask = self.streamingQueueTail
        let targetWindow = AccessibilityBridge.focusedWindow(of: target.pid)

        let nextTask = Task { @MainActor [weak self] in
            if let previousTask {
                await previousTask.value
            }
            guard let self, !Task.isCancelled, self.streamingGeneration == activeStreamGen else { return }

            do {
                let stt = try ProviderFactory.makeSTT(
                    settings: currentSettings,
                    secrets: keychain,
                    modelManager: modelManager
                )
                let result = try await processor.process(
                    audio: chunk,
                    settings: currentSettings,
                    stt: stt,
                    resolveLLM: {
                        try ProviderFactory.makeLLM(settings: currentSettings, secrets: keychain)
                    },
                    context: dictationContext
                )

                guard !Task.isCancelled, self.streamingGeneration == activeStreamGen else { return }

                self.streamingTotalDuration += result.durationSeconds
                let cleaned = result.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty || result.shouldPressEnter {
                    let needsLeadingSpace = self.streamingInsertedCount > 0
                        && !cleaned.isEmpty
                        && !cleaned.hasPrefix("\n")
                        && !(cleaned.first.map { ".,!?;:".contains($0) } ?? false)
                    let toInsert = needsLeadingSpace ? (" " + cleaned) : cleaned

                    await AccessibilityBridge.waitForPendingPaste()
                    guard !Task.isCancelled, self.streamingGeneration == activeStreamGen else { return }
                    let outcome = AccessibilityBridge.insertText(
                        toInsert,
                        pressEnter: result.shouldPressEnter,
                        preserveClipboard: currentSettings.preserveClipboard,
                        expectedTargetPID: target.pid,
                        expectedBundleID: target.bundleID,
                        expectedWindow: targetWindow
                    )
                    if case .notInserted(let reason) = outcome {
                        self.streamingInsertionFailure = reason
                    } else if !cleaned.isEmpty {
                        self.streamingInsertedCount += 1
                    }
                    if !cleaned.isEmpty {
                        self.streamingCombinedRaw.append(result.rawTranscript)
                        self.streamingCombinedFinal.append(cleaned)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.streamingGeneration == activeStreamGen else { return }
                self.lastError = error.localizedDescription
                self.pill.show(state: .error(error.localizedDescription))
            }

            if isFinal {
                self.commitStreamingHistoryAndFinish(
                    generation: activeStreamGen,
                    style: effectiveStyle
                )
            }
        }
        streamingQueueTail = nextTask
    }

    private func finalizeStreamingSession(tailChunk: AudioCaptureResult?) {
        let activeStreamGen = streamingGeneration
        let target = recordingTarget
        let effectiveStyle = Self.style(for: target, settings)

        if let tailChunk {
            isProcessing = true
            activity = "Transcribing…"
            pill.show(state: .transcribing)
            enqueueStreamingChunk(tailChunk, isFinal: true)
            return
        }

        let previousTask = streamingQueueTail
        if previousTask == nil {
            commitStreamingHistoryAndFinish(generation: activeStreamGen, style: effectiveStyle)
            return
        }

        isProcessing = true
        activity = "Finishing…"
        pill.show(state: .transcribing)
        streamingQueueTail = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self, self.streamingGeneration == activeStreamGen else { return }
            self.commitStreamingHistoryAndFinish(generation: activeStreamGen, style: effectiveStyle)
        }
    }

    private func commitStreamingHistoryAndFinish(generation: UInt64, style: DictationStyle) {
        guard streamingGeneration == generation else { return }
        isProcessing = false
        streamingQueueTail = nil
        activity = nil

        if !streamingCombinedFinal.isEmpty {
            let entry = HistoryEntry(
                rawText: streamingCombinedRaw.joined(separator: " "),
                finalText: streamingCombinedFinal.joined(separator: " "),
                style: style,
                durationSeconds: streamingTotalDuration,
                wasCommandMode: false
            )
            record(entry)
        }

        if !isRecording {
            if let reason = streamingInsertionFailure {
                pill.show(state: .notice(streamingCombinedFinal.isEmpty ? reason : "\(reason) — Copy from History"))
            } else {
                pill.hide()
            }
        }
    }

    // MARK: - Stats

    /// Menu edits have no recording, so they are not dictated words.
    private var dictated: [HistoryEntry] { history.filter { $0.durationSeconds > 0 } }

    public var wordsThisWeek: Int {
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        return dictated
            .filter { $0.timestamp >= weekAgo }
            .reduce(0) { $0 + $1.wordCount }
    }

    public var averageWPM: Int {
        let totalWords = dictated.reduce(0) { $0 + $1.wordCount }
        let totalSeconds = dictated.reduce(0.0) { $0 + $1.durationSeconds }
        guard totalSeconds > 1 else { return 0 }
        return Int((Double(totalWords) / totalSeconds) * 60.0)
    }

    public var estimatedMinutesSaved: Int {
        let totalWords = dictated.reduce(0) { $0 + $1.wordCount }
        let typingMinutes = Double(totalWords) / 45.0
        let speakingMinutes = history.reduce(0.0) { $0 + $1.durationSeconds } / 60.0
        return max(0, Int((typingMinutes - speakingMinutes).rounded()))
    }

    /// With history off the entry stays in memory, so a dictation that could not be inserted can still be copied.
    private func record(_ entry: HistoryEntry) {
        var entry = entry
        entry.sessionOnly = !settings.saveHistory
        history.insert(entry, at: 0)
        // The store applies the size limit to what it writes.
        if settings.saveHistory { store.saveHistory(history) }
    }

    func deleteHistoryEntry(id: UUID) -> Bool {
        guard let remaining = store.deleteHistoryEntry(id: id, from: history) else { return false }
        history = remaining
        return true
    }

    public func clearHistory() {
        history.removeAll()
        if !store.saveHistory(history) {
            lastError = "Failed to clear history on disk."
        }
    }
}

private final class EditMenuTarget: NSObject {
    var chosen: TextEdit?
    @MainActor @objc func choose(_ sender: NSMenuItem) { chosen = sender.representedObject as? TextEdit }
}

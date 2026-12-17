import AppKit
import AVFoundation
import Foundation
import OrraCore
import SwiftUI

@MainActor
@Observable
public final class AppController {
    public var settings: OrraSettings
    public var history: [HistoryEntry]
    public var inputDevices: [AudioInputDevice] = []
    public var triggerKey: TalkTriggerKey = .fnGlobe {
        didSet {
            hotkeyMonitor.setTriggerKey(triggerKey)
            UserDefaults.standard.set(triggerKey.rawValue, forKey: "orra.triggerKey")
        }
    }

    public var isRecording = false
    public var isProcessing = false
    public var statusText = "Ready"
    public var lastError: String?
    public var accessibilityGranted = false
    public var hotkeyActive = false
    public var microphoneStatus: AVAuthorizationStatus = .notDetermined

    private let store = SettingsStore()
    private let keychain = KeychainStore()
    private let recorder = AudioRecorder()
    private let processor = DictationProcessor()
    private let pill = FloatingPillController()
    private let hotkeyMonitor = GlobalHotkeyMonitor()

    public init() {
        self.settings = store.loadSettings()
        self.history = store.loadHistory()
        if let savedKey = UserDefaults.standard.string(forKey: "orra.triggerKey"),
           let parsed = TalkTriggerKey(rawValue: savedKey) {
            self.triggerKey = parsed
        }
        hotkeyMonitor.setTriggerKey(triggerKey)

        recorder.onLevelUpdate = { [weak self] level in
            Task { @MainActor in
                self?.pill.updateLevel(level)
            }
        }

        hotkeyMonitor.onAction = { [weak self] action in
            Task { @MainActor in
                self?.handleGestureAction(action)
            }
        }

        refreshDevices()
        refreshPermissions()
        startHotkeyMonitorIfPossible()
    }

    // MARK: - Permissions & Hardware

    public func refreshDevices() {
        inputDevices = AudioRecorder.listInputDevices()
    }

    public func refreshPermissions() {
        accessibilityGranted = AccessibilityBridge.isTrusted(prompt: false)
        microphoneStatus = AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public func requestMicrophoneAccess() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
    }

    public func promptAccessibilityAccess() {
        _ = AccessibilityBridge.isTrusted(prompt: true)
        refreshPermissions()
        startHotkeyMonitorIfPossible()
    }

    public func startHotkeyMonitorIfPossible() {
        hotkeyActive = hotkeyMonitor.start()
    }

    // MARK: - Settings & Keychain

    public func persistSettings() {
        store.saveSettings(settings)
    }

    public func apiKey(forAccount account: String) -> String {
        guard !account.isEmpty else { return "" }
        return keychain.readSecret(forKey: account) ?? ""
    }

    public func saveAPIKey(_ value: String, forAccount account: String) {
        guard !account.isEmpty else { return }
        do {
            try keychain.save(secret: value, forKey: account)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Recording Lifecycle

    public func toggleManualRecording() {
        if isRecording {
            stopAndTranscribe()
        } else {
            startRecording(handsFree: true)
        }
    }

    private func handleGestureAction(_ action: TalkGestureAction) {
        switch action {
        case .none:
            break
        case .startRecording(let handsFree):
            startRecording(handsFree: handsFree)
        case .lockHandsFree:
            pill.show(state: .listening(handsFree: true))
            statusText = "Listening (Hands-Free)"
        case .stopAndTranscribe:
            stopAndTranscribe()
        case .cancelRecording:
            cancelRecording()
        }
    }

    private func startRecording(handsFree: Bool) {
        guard !isRecording, !isProcessing else { return }

        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            requestMicrophoneAccess()
            return
        }

        do {
            try recorder.start(preferredDeviceUID: settings.preferredMicUID)
            isRecording = true
            lastError = nil
            statusText = handsFree ? "Listening (Hands-Free)" : "Listening"
            pill.show(state: .listening(handsFree: handsFree))
        } catch {
            lastError = error.localizedDescription
            statusText = "Mic error"
            pill.show(state: .error(error.localizedDescription))
        }
    }

    private func cancelRecording() {
        recorder.cancel()
        isRecording = false
        statusText = "Ready"
        pill.hide()
    }

    private func stopAndTranscribe() {
        guard isRecording else { return }
        isRecording = false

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
        let selectedText = AccessibilityBridge.readSelectedText()
        let activeAppName = AccessibilityBridge.frontmostAppName()

        isProcessing = true
        statusText = "Transcribing…"
        pill.show(state: .transcribing)

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isProcessing = false
            }

            do {
                let stt = try ProviderFactory.makeSTT(settings: currentSettings, secrets: self.keychain)
                let llm = try ProviderFactory.makeLLM(settings: currentSettings, secrets: self.keychain)

                let result = try await self.processor.process(
                    audio: captured,
                    settings: currentSettings,
                    stt: stt,
                    llm: llm,
                    selectedText: selectedText,
                    activeAppName: activeAppName
                )

                self.pill.hide()
                self.statusText = "Ready"
                self.lastError = nil

                guard !result.finalText.isEmpty || result.shouldPressEnter else { return }

                AccessibilityBridge.insertText(
                    result.finalText,
                    pressEnter: result.shouldPressEnter,
                    preserveClipboard: currentSettings.preserveClipboard
                )

                let entry = HistoryEntry(
                    rawText: result.rawTranscript,
                    finalText: result.finalText,
                    style: currentSettings.style,
                    durationSeconds: result.durationSeconds,
                    wasCommandMode: result.wasCommandMode
                )
                self.history.insert(entry, at: 0)
                self.store.saveHistory(self.history)
            } catch {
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
        // Compared against ~45 WPM average typing speed.
        let totalWords = history.reduce(0) { $0 + $1.wordCount }
        let typingMinutes = Double(totalWords) / 45.0
        let speakingMinutes = history.reduce(0.0) { $0 + $1.durationSeconds } / 60.0
        return max(0, Int((typingMinutes - speakingMinutes).rounded()))
    }

    public func clearHistory() {
        history.removeAll()
        store.saveHistory(history)
    }
}

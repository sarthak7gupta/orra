import AVFoundation
import Foundation
import Speech

/// Strictly on-device speech recognition backed by Apple's Speech.framework.
/// Never falls back to Apple cloud servers; supports Task cancellation and bounded timeout.
public struct AppleSpeechSTTProvider: STTProvider {
    public let timeoutSeconds: Double

    public init(timeoutSeconds: Double = 30.0) {
        self.timeoutSeconds = timeoutSeconds
    }

    public static func authorizationStatus() -> SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    public static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public static func supportsOnDevice(languages: [String] = []) -> Bool {
        let locale = resolvedLocale(for: languages)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            return false
        }
        return recognizer.supportsOnDeviceRecognition
    }

    /// A recognizer listens for one language: the Mac's own if selected, else the first.
    public static func resolvedLocale(for languages: [String]) -> Locale {
        let own = Locale.current.language.languageCode?.identifier
        return (languages.first { SpeechLanguage.base($0) == own } ?? languages.first).map(Locale.init(identifier:)) ?? .current
    }

    public func transcribe(
        audio: AudioCaptureResult,
        languages: [String],
        hintPrompt: String?
    ) async throws -> String {
        guard !audio.samples.isEmpty else {
            throw OrraError.emptyAudio
        }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw OrraError.speechPermissionDenied
        }

        let locale = Self.resolvedLocale(for: languages)
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw OrraError.onDeviceSpeechUnavailable(locale.identifier)
        }

        // Strict offline guarantee: never silently transmit audio to Apple servers.
        guard recognizer.supportsOnDeviceRecognition else {
            throw OrraError.onDeviceSpeechUnavailable(locale.identifier)
        }

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(audio.sampleRate),
            channels: 1,
            interleaved: false
        ), let pcmBuffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(audio.samples.count)
        ) else {
            throw OrraError.audioCaptureFailed("Could not prepare PCM buffer for Apple Speech.")
        }

        pcmBuffer.frameLength = AVAudioFrameCount(audio.samples.count)
        if let dst = pcmBuffer.floatChannelData?[0] {
            let scale = 1.0 / Float(Int16.max)
            for i in 0..<audio.samples.count {
                dst[i] = Float(audio.samples[i]) * scale
            }
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = true
        if let hintPrompt, !hintPrompt.isEmpty {
            request.contextualStrings = hintPrompt
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        request.append(pcmBuffer)
        request.endAudio()

        final class RecognitionSession: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<String, Error>?
            private var recognitionTask: SFSpeechRecognitionTask?
            private var retainedRecognizer: SFSpeechRecognizer?
            private var timeoutWork: DispatchWorkItem?
            private var finished = false

            func start(
                recognizer: SFSpeechRecognizer,
                request: SFSpeechAudioBufferRecognitionRequest,
                timeoutSeconds: Double,
                continuation: CheckedContinuation<String, Error>
            ) {
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                self.retainedRecognizer = recognizer

                let timeout = DispatchWorkItem { [weak self] in
                    self?.finish(with: .failure(OrraError.audioCaptureFailed("Apple Speech recognition timed out.")))
                }
                self.timeoutWork = timeout
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + timeoutSeconds,
                    execute: timeout
                )

                let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    if let error {
                        let nsErr = error as NSError
                        // Treat "No speech detected" (kAFAssistantErrorDomain 1110 / 203) as empty transcript.
                        if nsErr.domain == "kAFAssistantErrorDomain" && (nsErr.code == 1110 || nsErr.code == 203) {
                            self?.finish(with: .success(""))
                        } else {
                            self?.finish(with: .failure(OrraError.audioCaptureFailed(error.localizedDescription)))
                        }
                        return
                    }
                    if let result, result.isFinal {
                        self?.finish(with: .success(result.bestTranscription.formattedString))
                    }
                }
                self.recognitionTask = task
                lock.unlock()
            }

            func cancel() {
                finish(with: .failure(CancellationError()))
            }

            private func finish(with result: Result<String, Error>) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                let cont = continuation
                let task = recognitionTask
                let timeout = timeoutWork
                continuation = nil
                recognitionTask = nil
                retainedRecognizer = nil
                timeoutWork = nil
                lock.unlock()

                timeout?.cancel()
                if case .failure = result {
                    task?.cancel()
                }
                cont?.resume(with: result)
            }
        }

        let session = RecognitionSession()
        let timeout = self.timeoutSeconds

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(
                    recognizer: recognizer,
                    request: request,
                    timeoutSeconds: timeout,
                    continuation: continuation
                )
            }
        } onCancel: {
            session.cancel()
        }
    }
}

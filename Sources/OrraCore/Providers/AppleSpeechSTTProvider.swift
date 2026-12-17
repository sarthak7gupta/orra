import AVFoundation
import Foundation
import Speech

/// Zero-download on-device speech recognition backed by Apple's Speech.framework.
/// Feeds 16 kHz PCM samples directly from RAM (no temporary audio files written to disk).
public struct AppleSpeechSTTProvider: STTProvider {
    public init() {}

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

    public func transcribe(
        audio: AudioCaptureResult,
        language: String?,
        hintPrompt: String?
    ) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw OrraError.speechPermissionDenied
        }

        let locale: Locale
        if let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            locale = Locale(identifier: language)
        } else {
            locale = Locale.current
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw OrraError.audioCaptureFailed("Apple Speech recognizer is unavailable for \(locale.identifier).")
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
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        if let hintPrompt, !hintPrompt.isEmpty {
            request.contextualStrings = hintPrompt
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        request.append(pcmBuffer)
        request.endAudio()

        return try await withCheckedThrowingContinuation { continuation in
            final class OnceGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func run(_ block: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !resumed else { return }
                    resumed = true
                    block()
                }
            }

            let once = OnceGuard()
            var task: SFSpeechRecognitionTask?
            task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    once.run {
                        task?.cancel()
                        continuation.resume(throwing: OrraError.audioCaptureFailed(error.localizedDescription))
                    }
                    return
                }
                if let result, result.isFinal {
                    once.run {
                        continuation.resume(returning: result.bestTranscription.formattedString)
                    }
                }
            }
        }
    }
}

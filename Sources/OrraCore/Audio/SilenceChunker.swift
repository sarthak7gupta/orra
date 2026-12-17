import Foundation

/// Pure, deterministic voice-activity silence detector for sentence-by-sentence dictation.
/// Triggers a chunk flush once the speaker has spoken and then paused for `silenceDuration`,
/// provided at least `minChunkDuration` of audio has accumulated since the last flush.
public struct SilenceChunker: Sendable {
    public let speechThreshold: Float
    public let silenceDuration: TimeInterval
    public let minChunkDuration: TimeInterval
    public let sampleRate: Double

    private var hasHeardSpeech = false
    private var silenceStartedAt: TimeInterval?

    public init(
        speechThreshold: Float = 0.035,
        silenceDuration: TimeInterval = 1.15,
        minChunkDuration: TimeInterval = 0.75,
        sampleRate: Double = 16_000
    ) {
        self.speechThreshold = speechThreshold
        self.silenceDuration = silenceDuration
        self.minChunkDuration = minChunkDuration
        self.sampleRate = sampleRate
    }

    public mutating func reset() {
        hasHeardSpeech = false
        silenceStartedAt = nil
    }

    /// Feeds the latest normalized RMS level (0...1), uptime timestamp, and buffered sample count.
    /// Returns `true` when the caller should drain and transcribe the current sentence chunk.
    public mutating func ingest(level: Float, at timestamp: TimeInterval, bufferedSamples: Int) -> Bool {
        if level >= speechThreshold {
            hasHeardSpeech = true
            silenceStartedAt = nil
            return false
        }

        guard hasHeardSpeech else {
            return false
        }

        if silenceStartedAt == nil {
            silenceStartedAt = timestamp
            return false
        }

        guard let silenceStart = silenceStartedAt,
              timestamp - silenceStart >= silenceDuration else {
            return false
        }

        let bufferedSeconds = sampleRate > 0 ? Double(bufferedSamples) / sampleRate : 0
        guard bufferedSeconds >= minChunkDuration else {
            return false
        }

        reset()
        return true
    }
}

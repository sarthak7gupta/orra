import Foundation
import OrraCore
import Testing

@Suite("SilenceChunker & InsertionMode")
struct SilenceChunkerTests {
    @Test("Triggers chunk flush after speech followed by silence pause above minChunkDuration")
    func triggersAfterSpeechAndPause() {
        var chunker = SilenceChunker(speechThreshold: 0.04, silenceDuration: 1.0, minChunkDuration: 0.75)

        // Initial silence before speaking should never trigger
        #expect(chunker.ingest(level: 0.01, at: 0.0, bufferedSamples: 16_000) == false)
        #expect(chunker.ingest(level: 0.01, at: 2.0, bufferedSamples: 32_000) == false)

        // Speech detected
        #expect(chunker.ingest(level: 0.12, at: 2.2, bufferedSamples: 35_000) == false)

        // Brief pause (< 1.0s) should not trigger
        #expect(chunker.ingest(level: 0.01, at: 2.5, bufferedSamples: 40_000) == false)
        #expect(chunker.ingest(level: 0.01, at: 3.1, bufferedSamples: 49_000) == false)

        // Speech resumes -> resets silence timer
        #expect(chunker.ingest(level: 0.10, at: 3.2, bufferedSamples: 51_000) == false)

        // Silence begins at 3.5, hits >= 1.0s at 4.5 -> triggers flush!
        #expect(chunker.ingest(level: 0.01, at: 3.5, bufferedSamples: 56_000) == false)
        #expect(chunker.ingest(level: 0.01, at: 4.4, bufferedSamples: 70_000) == false)
        #expect(chunker.ingest(level: 0.01, at: 4.5, bufferedSamples: 72_000) == true)

        // Immediately after flush, silence alone must NOT re-trigger until new speech arrives
        #expect(chunker.ingest(level: 0.01, at: 6.0, bufferedSamples: 24_000) == false)
    }

    @Test("Suppresses flush when buffered audio is shorter than minChunkDuration")
    func enforcesMinChunkDuration() {
        var chunker = SilenceChunker(speechThreshold: 0.04, silenceDuration: 1.0, minChunkDuration: 0.75)
        #expect(chunker.ingest(level: 0.10, at: 0.1, bufferedSamples: 1_600) == false)
        #expect(chunker.ingest(level: 0.01, at: 0.2, bufferedSamples: 3_200) == false)
        // 1.2s of silence elapsed, but only 0.5s (8,000 samples) buffered -> wait
        #expect(chunker.ingest(level: 0.01, at: 1.4, bufferedSamples: 8_000) == false)
        // Once >= 0.75s (12,000 samples) buffered -> flush
        #expect(chunker.ingest(level: 0.01, at: 1.5, bufferedSamples: 12_000) == true)
    }

    @Test("OrraSettings decodes insertionMode forward-compatibly with allAtOnce default")
    func forwardCompatibleInsertionMode() throws {
        let missing = try JSONDecoder().decode(OrraSettings.self, from: Data("{}".utf8))
        #expect(missing.insertionMode == .allAtOnce)

        let unknown = try JSONDecoder().decode(OrraSettings.self, from: Data(#"{"insertionMode":"futureMode"}"#.utf8))
        #expect(unknown.insertionMode == .allAtOnce)

        let streaming = try JSONDecoder().decode(OrraSettings.self, from: Data(#"{"insertionMode":"sentenceBySentence"}"#.utf8))
        #expect(streaming.insertionMode == .sentenceBySentence)
    }
}

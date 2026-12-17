import Foundation
import OrraCore
import Testing

@Suite("WAVEncoder")
struct WAVEncoderTests {
    @Test("Emits valid 44-byte header for empty samples")
    func emptySamples() {
        let data = WAVEncoder.encode(samples: [], sampleRate: 16_000, channels: 1)
        #expect(data.count == 44)
        #expect(String(data: data.prefix(4), encoding: .ascii) == "RIFF")
        #expect(String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE")
        // riffChunkSize = 36, dataSize = 0
        #expect(readUInt32LE(data, offset: 4) == 36)
        #expect(readUInt32LE(data, offset: 40) == 0)
    }

    @Test("Encodes exact PCM header fields and sample payload")
    func headerLayoutAndPayload() {
        let samples: [Int16] = [0, 1000, -1000, 32767]
        let data = WAVEncoder.encode(samples: samples, sampleRate: 16_000, channels: 1)
        #expect(data.count == 44 + samples.count * 2)
        #expect(readUInt32LE(data, offset: 4) == 36 + 8)
        #expect(readUInt16LE(data, offset: 20) == 1)      // PCM
        #expect(readUInt16LE(data, offset: 22) == 1)      // Mono
        #expect(readUInt32LE(data, offset: 24) == 16_000) // Sample rate
        #expect(readUInt32LE(data, offset: 28) == 32_000) // Byte rate
        #expect(readUInt16LE(data, offset: 32) == 2)      // Block align
        #expect(readUInt16LE(data, offset: 34) == 16)     // Bits per sample
        #expect(readUInt32LE(data, offset: 40) == 8)      // Data size
    }

    @Test("floatToInt16 clamps bounds and maps NaN/infinity safely to 0")
    func floatConversionSafety() {
        let converted = WAVEncoder.floatToInt16([-2.0, -1.0, 0.0, 1.0, 2.0, .nan, .infinity, -.infinity])
        #expect(converted == [-32767, -32767, 0, 32767, 32767, 0, 0, 0])
    }

    private func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}

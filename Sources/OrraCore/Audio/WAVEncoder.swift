import Foundation

/// Encodes mono 16-bit PCM samples into an in-memory WAV buffer.
public enum WAVEncoder {
    /// Maximum samples encodable safely within 32-bit RIFF chunk size (and ~24 MB cloud limit).
    public static let maxSampleCount = 12_000_000

    public static func encode(
        samples: [Int16],
        sampleRate: UInt32 = 16_000,
        channels: UInt16 = 1
    ) -> Data {
        let clampedCount = min(samples.count, maxSampleCount)
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize: UInt32 = UInt32(clampedCount * MemoryLayout<Int16>.size)
        let riffChunkSize: UInt32 = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        data.append(littleEndian: riffChunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        data.append(littleEndian: UInt32(16))             // Subchunk1Size (PCM)
        data.append(littleEndian: UInt16(1))              // AudioFormat (1 = PCM)
        data.append(littleEndian: channels)
        data.append(littleEndian: sampleRate)
        data.append(littleEndian: byteRate)
        data.append(littleEndian: blockAlign)
        data.append(littleEndian: bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        data.append(littleEndian: dataSize)

        if clampedCount > 0 {
            samples.withUnsafeBufferPointer { buffer in
                if let baseAddress = buffer.baseAddress {
                    let raw = UnsafeRawBufferPointer(start: baseAddress, count: Int(dataSize))
                    data.append(contentsOf: raw)
                }
            }
        }
        return data
    }

    public static func floatToInt16(_ samples: [Float]) -> [Int16] {
        var out = [Int16]()
        out.reserveCapacity(samples.count)
        for sample in samples {
            guard sample.isFinite else {
                out.append(0)
                continue
            }
            let clamped = max(-1.0, min(1.0, sample))
            out.append(Int16(clamped * Float(Int16.max)))
        }
        return out
    }
}

private extension Data {
    mutating func append<T: FixedWidthInteger>(littleEndian value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { bytes in
            append(contentsOf: bytes)
        }
    }
}

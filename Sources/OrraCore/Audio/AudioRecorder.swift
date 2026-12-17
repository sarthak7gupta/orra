import AVFoundation
import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Sendable, Equatable {
    public let id: String // CoreAudio UID
    public let name: String
    public let deviceID: AudioDeviceID

    public init(id: String, name: String, deviceID: AudioDeviceID) {
        self.id = id
        self.name = name
        self.deviceID = deviceID
    }
}

/// Captures microphone audio into RAM as 16 kHz mono 16-bit PCM WAV.
/// Zero temporary files written to disk.
public final class AudioRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var capturedSamples: [Int16] = []
    private var startedAt: Date?
    private var isRecordingFlag = false

    public var onLevelUpdate: (@Sendable (Float) -> Void)?

    public init() {}

    public var isRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRecordingFlag
    }

    public static func listInputDevices() -> [AudioInputDevice] {
        var propertyAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize
        ) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &propertyAddress,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { deviceID -> AudioInputDevice? in
            guard hasInputChannels(deviceID) else { return nil }
            guard let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) else {
                return nil
            }
            return AudioInputDevice(id: uid, name: name, deviceID: deviceID)
        }
    }

    public func start(preferredDeviceUID: String = "") throws {
        lock.lock()
        if isRecordingFlag {
            lock.unlock()
            return
        }
        capturedSamples.removeAll(keepingCapacity: true)
        startedAt = Date()
        isRecordingFlag = true
        lock.unlock()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if !preferredDeviceUID.isEmpty,
           let matched = Self.listInputDevices().first(where: { $0.id == preferredDeviceUID }),
           let audioUnit = inputNode.audioUnit {
            var devID = matched.deviceID
            AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            resetState()
            throw OrraError.audioCaptureFailed("No active microphone input format available.")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            resetState()
            throw OrraError.audioCaptureFailed("Could not create 16 kHz audio converter.")
        }

        let levelCallback = onLevelUpdate

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            // Compute RMS level on incoming buffer for waveform UI.
            if let channelData = buffer.floatChannelData?[0] {
                let frameLength = Int(buffer.frameLength)
                var sumSquares: Float = 0
                for i in 0..<frameLength {
                    let s = channelData[i]
                    sumSquares += s * s
                }
                let rms = frameLength > 0 ? sqrt(sumSquares / Float(frameLength)) : 0
                let normalized = min(1.0, max(0.0, rms * 5.0))
                levelCallback?(normalized)
            }

            // Convert to 16 kHz mono PCM.
            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                return
            }

            var error: NSError?
            var consumed = false
            converter.convert(to: converted, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard error == nil,
                  let floatData = converted.floatChannelData?[0],
                  converted.frameLength > 0 else {
                return
            }

            let count = Int(converted.frameLength)
            var int16Chunk = [Int16]()
            int16Chunk.reserveCapacity(count)
            for i in 0..<count {
                let clamped = max(-1.0, min(1.0, floatData[i]))
                int16Chunk.append(Int16(clamped * Float(Int16.max)))
            }

            self.lock.lock()
            if self.isRecordingFlag {
                self.capturedSamples.append(contentsOf: int16Chunk)
            }
            self.lock.unlock()
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            resetState()
            throw OrraError.audioCaptureFailed(error.localizedDescription)
        }

        lock.lock()
        self.engine = engine
        lock.unlock()
    }

    public func stop() throws -> AudioCaptureResult {
        lock.lock()
        let activeEngine = engine
        let samples = capturedSamples
        let start = startedAt
        engine = nil
        capturedSamples.removeAll(keepingCapacity: false)
        startedAt = nil
        isRecordingFlag = false
        lock.unlock()

        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }

        onLevelUpdate?(0)

        guard !samples.isEmpty else {
            throw OrraError.emptyAudio
        }

        let duration = start.map { Date().timeIntervalSince($0) } ?? Double(samples.count) / 16_000.0
        let wav = WAVEncoder.encode(samples: samples, sampleRate: 16_000, channels: 1)
        return AudioCaptureResult(wavData: wav, durationSeconds: max(0.05, duration))
    }

    public func cancel() {
        lock.lock()
        let activeEngine = engine
        engine = nil
        capturedSamples.removeAll(keepingCapacity: false)
        startedAt = nil
        isRecordingFlag = false
        lock.unlock()

        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }
        onLevelUpdate?(0)
    }

    private func resetState() {
        lock.lock()
        engine = nil
        capturedSamples.removeAll(keepingCapacity: false)
        startedAt = nil
        isRecordingFlag = false
        lock.unlock()
    }

    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return false
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }
        let bufferList = rawPtr.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, bufferList) == noErr else {
            return false
        }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.contains { $0.mNumberChannels > 0 }
    }

    private static func stringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfStr) { ptr in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let unwrapped = cfStr?.takeRetainedValue() else {
            return nil
        }
        return unwrapped as String
    }
}

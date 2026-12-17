import Accelerate
import AVFoundation
import CoreAudio
import Foundation

public struct AudioInputDevice: Identifiable, Sendable, Equatable {
    public let id: String // CoreAudio UID
    public let name: String
    public let deviceID: AudioDeviceID
    public let isBuiltIn: Bool
    public let isBluetooth: Bool

    public init(
        id: String,
        name: String,
        deviceID: AudioDeviceID,
        isBuiltIn: Bool = false,
        isBluetooth: Bool = false
    ) {
        self.id = id
        self.name = name
        self.deviceID = deviceID
        self.isBuiltIn = isBuiltIn
        self.isBluetooth = isBluetooth
    }
}

/// Captures microphone audio into RAM as 16 kHz mono 16-bit PCM.
/// Zero temporary files written to disk; bounded to 10 minutes (~19.2 MB) to prevent unbounded RAM growth.
public final class AudioRecorder: @unchecked Sendable {
    /// 10 minutes at 16 kHz mono (~19.2 MB WAV, safely under Groq/OpenAI 25 MB upload limit).
    public static let maxCapturedSamples = 16_000 * 60 * 10

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var capturedSamples: [Int16] = []
    private var isRecordingFlag = false
    private var generation: UInt64 = 0
    private var lastLevelEmitTime: TimeInterval = 0
    private var levelCallback: (@Sendable (Float) -> Void)?
    private var configChangeObserver: NSObjectProtocol?

    public var onDeviceConfigurationChanged: (@Sendable () -> Void)?

    public init() {}

    public func setOnLevelUpdate(_ handler: (@Sendable (Float) -> Void)?) {
        lock.lock()
        levelCallback = handler
        lock.unlock()
    }

    public var isRecording: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRecordingFlag
    }

    public var currentSampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return capturedSamples.count
    }

    /// Atomically drains the currently buffered 16 kHz PCM samples without stopping the live audio tap.
    /// Used by sentence-by-sentence dictation mode so speech continues uninterrupted between chunks.
    public func drainCurrentChunk() -> AudioCaptureResult? {
        lock.lock()
        defer { lock.unlock() }
        guard isRecordingFlag, !capturedSamples.isEmpty else { return nil }
        let chunk = capturedSamples
        capturedSamples.removeAll(keepingCapacity: true)
        return AudioCaptureResult(samples: chunk, sampleRate: 16_000)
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
            guard isDeviceAlive(deviceID), hasInputChannels(deviceID) else { return nil }
            guard let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(deviceID, selector: kAudioObjectPropertyName) else {
                return nil
            }
            let transport = transportType(deviceID)
            let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
            let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
                || transport == kAudioDeviceTransportTypeBluetoothLE
            return AudioInputDevice(
                id: uid,
                name: name,
                deviceID: deviceID,
                isBuiltIn: isBuiltIn,
                isBluetooth: isBluetooth
            )
        }
    }

    /// Pure, unit-testable input device selection policy.
    /// Avoids forcing AirPods / Bluetooth headsets into muffled 16 kHz HFP call mode when `avoidBluetoothHFP` is enabled.
    public static func selectInputDevice(
        devices: [AudioInputDevice],
        defaultID: AudioDeviceID?,
        preferredUID: String,
        avoidBluetoothHFP: Bool
    ) -> AudioDeviceID? {
        if !preferredUID.isEmpty,
           let matched = devices.first(where: { $0.id == preferredUID }) {
            return matched.deviceID
        }
        guard avoidBluetoothHFP,
              let defaultID,
              let defaultDev = devices.first(where: { $0.deviceID == defaultID }),
              defaultDev.isBluetooth else {
            return nil
        }
        // Prefer Built-in Mac mic; on desktop Macs (Mac mini/Studio) fall back to any non-Bluetooth wired/USB mic.
        if let builtIn = devices.first(where: { $0.isBuiltIn }) {
            return builtIn.deviceID
        }
        return devices.first(where: { !$0.isBluetooth })?.deviceID
    }

    public static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    public func start(preferredDeviceUID: String = "", avoidBluetoothHFP: Bool = true) throws {
        lock.lock()
        if isRecordingFlag {
            lock.unlock()
            return
        }
        generation &+= 1
        let activeGeneration = generation
        capturedSamples.removeAll(keepingCapacity: true)
        lastLevelEmitTime = 0
        isRecordingFlag = true
        let callback = levelCallback
        lock.unlock()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        let devices = Self.listInputDevices()
        let targetDeviceID = Self.selectInputDevice(
            devices: devices,
            defaultID: Self.defaultInputDeviceID(),
            preferredUID: preferredDeviceUID,
            avoidBluetoothHFP: avoidBluetoothHFP
        )

        if let dev = targetDeviceID, let audioUnit = inputNode.audioUnit {
            var devID = dev
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                // Fall back to system default cleanly without crashing.
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            resetIfGenerationMatches(activeGeneration)
            throw OrraError.audioCaptureFailed("No active microphone input format available.")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            resetIfGenerationMatches(activeGeneration)
            throw OrraError.audioCaptureFailed("Could not create 16 kHz audio converter.")
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            // Compute RMS efficiently via vDSP and throttle UI updates to ~30 Hz.
            if let channelData = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                let now = ProcessInfo.processInfo.systemUptime
                var shouldEmit = false
                self.lock.lock()
                if now - self.lastLevelEmitTime >= (1.0 / 30.0) {
                    self.lastLevelEmitTime = now
                    shouldEmit = true
                }
                self.lock.unlock()

                if shouldEmit {
                    var rms: Float = 0
                    vDSP_rmsqv(channelData, 1, &rms, vDSP_Length(buffer.frameLength))
                    let normalized = rms.isFinite ? min(1.0, max(0.0, rms * 5.0)) : 0
                    callback?(normalized)
                }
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
            let floatSlice = Array(UnsafeBufferPointer(start: floatData, count: count))
            let int16Chunk = WAVEncoder.floatToInt16(floatSlice)

            self.lock.lock()
            if self.isRecordingFlag && self.generation == activeGeneration {
                let remaining = Self.maxCapturedSamples - self.capturedSamples.count
                if remaining > 0 {
                    if int16Chunk.count <= remaining {
                        self.capturedSamples.append(contentsOf: int16Chunk)
                    } else {
                        self.capturedSamples.append(contentsOf: int16Chunk.prefix(remaining))
                    }
                }
            }
            self.lock.unlock()
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            resetIfGenerationMatches(activeGeneration)
            throw OrraError.audioCaptureFailed(error.localizedDescription)
        }

        // Re-check under lock: if cancel()/stop() raced while engine.start() was running,
        // tear down the engine immediately so we never leak a live mic.
        let changeCallback = onDeviceConfigurationChanged
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let recorder = self else { return }
            // Apple warns against tearing down AVAudioEngine synchronously inside this callback.
            // Dispatch asynchronously off CoreAudio's internal queue and verify generation & running state.
            DispatchQueue.global(qos: .userInitiated).async {
                let shouldCancel: Bool = {
                    recorder.lock.lock()
                    defer { recorder.lock.unlock() }
                    guard recorder.isRecordingFlag && recorder.generation == activeGeneration else {
                        return false
                    }
                    // Only abort if the engine actually stopped running (ignore benign output-route changes).
                    if let active = recorder.engine, active.isRunning {
                        return false
                    }
                    return true
                }()
                guard shouldCancel else { return }
                recorder.cancel()
                changeCallback?()
            }
        }

        lock.lock()
        let stillActive = isRecordingFlag && generation == activeGeneration
        if stillActive {
            self.engine = engine
            self.configChangeObserver = observer
        }
        lock.unlock()

        if !stillActive {
            NotificationCenter.default.removeObserver(observer)
            inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    public func stop() throws -> AudioCaptureResult {
        lock.lock()
        let activeEngine = engine
        let activeObserver = configChangeObserver
        let samples = capturedSamples
        let callback = levelCallback
        engine = nil
        configChangeObserver = nil
        capturedSamples.removeAll(keepingCapacity: false)
        isRecordingFlag = false
        generation &+= 1
        lock.unlock()

        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }

        callback?(0)

        guard !samples.isEmpty else {
            throw OrraError.emptyAudio
        }

        // Derive duration from actual captured 16 kHz samples (excludes engine startup latency).
        return AudioCaptureResult(samples: samples, sampleRate: 16_000)
    }

    public func cancel() {
        lock.lock()
        let activeEngine = engine
        let activeObserver = configChangeObserver
        let callback = levelCallback
        engine = nil
        configChangeObserver = nil
        capturedSamples.removeAll(keepingCapacity: false)
        isRecordingFlag = false
        generation &+= 1
        lock.unlock()

        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        if let activeEngine {
            activeEngine.inputNode.removeTap(onBus: 0)
            activeEngine.stop()
        }
        callback?(0)
    }

    private func resetIfGenerationMatches(_ targetGeneration: UInt64) {
        lock.lock()
        if generation == targetGeneration {
            engine = nil
            capturedSamples.removeAll(keepingCapacity: false)
            isRecordingFlag = false
        }
        lock.unlock()
    }

    private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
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

    private static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 1
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else {
            return true
        }
        return alive != 0
    }

    private static func transportType(_ deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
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

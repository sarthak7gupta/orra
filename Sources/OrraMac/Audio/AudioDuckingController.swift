import AudioToolbox
import CoreAudio
import Foundation

/// Softly ducks system output volume while recording and restores the exact previous volume on stop/cancel.
/// - Skips restoration if the user manually adjusted volume while dictating.
/// - Persists ducking recovery state to UserDefaults so even a crash restores volume on next launch.
/// - Uses standard CoreAudio public properties (zero private APIs, zero Automation permission prompts).
@MainActor
public final class AudioDuckingController {
    private static let recoveryKey = "orra.duckingRecovery"
    private static let volumeMatchEpsilon: Float32 = 0.04

    private struct RecoveryRecord: Codable {
        let deviceID: UInt32
        let savedVolume: Float32
        let appliedVolume: Float32
    }

    private var activeRecord: RecoveryRecord?

    public init() {
        recoverAfterCrashIfNeeded()
    }

    public func duck(factor: Float32 = 0.25) {
        guard activeRecord == nil else { return }
        guard let deviceID = defaultOutputDeviceID(),
              let currentVolume = readVolume(deviceID: deviceID),
              currentVolume > 0.05 else {
            return
        }

        let targetVolume = max(0.02, currentVolume * factor)
        if writeVolume(targetVolume, deviceID: deviceID) {
            let record = RecoveryRecord(
                deviceID: deviceID,
                savedVolume: currentVolume,
                appliedVolume: targetVolume
            )
            activeRecord = record
            persistRecovery(record)
        }
    }

    public func restore() {
        guard let record = activeRecord else { return }
        activeRecord = nil
        clearRecovery()

        // Only restore if the device still reflects Orra's ducked volume (never overwrite manual user changes).
        if let current = readVolume(deviceID: record.deviceID),
           abs(current - record.appliedVolume) <= Self.volumeMatchEpsilon {
            _ = writeVolume(record.savedVolume, deviceID: record.deviceID)
        }
    }

    private func recoverAfterCrashIfNeeded() {
        guard let data = UserDefaults.standard.data(forKey: Self.recoveryKey),
              let record = try? JSONDecoder().decode(RecoveryRecord.self, from: data) else {
            return
        }
        clearRecovery()
        if let current = readVolume(deviceID: record.deviceID),
           abs(current - record.appliedVolume) <= Self.volumeMatchEpsilon {
            _ = writeVolume(record.savedVolume, deviceID: record.deviceID)
        }
    }

    private func persistRecovery(_ record: RecoveryRecord) {
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Self.recoveryKey)
        }
    }

    private func clearRecovery() {
        UserDefaults.standard.removeObject(forKey: Self.recoveryKey)
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

    private func readVolume(deviceID: AudioDeviceID) -> Float32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &volume) == noErr else {
            return nil
        }
        return volume
    }

    private func writeVolume(_ volume: Float32, deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr,
              isSettable.boolValue else {
            return false
        }
        var vol = max(0.0, min(1.0, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &vol) == noErr
    }
}

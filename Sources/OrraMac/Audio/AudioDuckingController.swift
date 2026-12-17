import AudioToolbox
import CoreAudio
import Foundation

/// Softly ducks system output volume while recording and restores the exact previous volume on stop/cancel.
/// Uses standard CoreAudio public properties (zero private APIs, zero Automation permission prompts).
@MainActor
public final class AudioDuckingController {
    private var savedDeviceID: AudioDeviceID?
    private var savedVolume: Float32?
    private var isDucked = false

    public init() {}

    public func duck(factor: Float32 = 0.25) {
        guard !isDucked else { return }
        guard let deviceID = defaultOutputDeviceID(),
              let currentVolume = readVolume(deviceID: deviceID),
              currentVolume > 0.05 else {
            return
        }

        let targetVolume = max(0.02, currentVolume * factor)
        if writeVolume(targetVolume, deviceID: deviceID) {
            savedDeviceID = deviceID
            savedVolume = currentVolume
            isDucked = true
        }
    }

    public func restore() {
        guard isDucked, let deviceID = savedDeviceID, let original = savedVolume else {
            isDucked = false
            savedDeviceID = nil
            savedVolume = nil
            return
        }
        _ = writeVolume(original, deviceID: deviceID)
        isDucked = false
        savedDeviceID = nil
        savedVolume = nil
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

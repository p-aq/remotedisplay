import CoreAudio
import Foundation

/// Which programs play into Remote Display Microphone, through its hidden feeder device, from
/// Core Audio's process objects (macOS 14). BlackHole lets any program play into the feeder, so
/// the app names one other than its engine, as it does for the camera (decision 0047). A
/// program that plays into an aggregate device built from the feeder isn't seen: Core Audio
/// lists the aggregate as its device.
enum MicrophoneFeeder {
    /// BlackHole's `kDriver_Name "_2_UID"` (the engine's `macos_mic_sink.rs`, FEEDER_UID).
    static let feederUID = "RemoteDisplayMicrophone_2_UID"

    /// The pids playing into the feeder (or the device `uid`) now; empty when none does, or it
    /// isn't installed.
    static func pids(uid: String = feederUID) -> [pid_t] {
        guard let feeder = device(uid: uid) else { return [] }
        return objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            .compactMap { process in
                guard uint32(process, kAudioProcessPropertyIsRunningOutput) == 1,
                      objects(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)
                          .contains(feeder)
                else { return nil }
                return uint32(process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) }
            }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func device(uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}

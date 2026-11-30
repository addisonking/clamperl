import CoreAudio
import Foundation

/// Mutes the built-in speakers so a closed-lid mac doesn't play out loud from a bag.
/// Never unmutes; the user does that themselves once the lid's back open.
@MainActor
final class SpeakerController {
    /// Mutes every built-in speaker that isn't already muted. True if any got muted.
    @discardableResult
    func muteBuiltInSpeakers() -> Bool {
        var mutedAny = false
        for device in Self.builtInSpeakers() where Self.isMuted(device) == false {
            if Self.setMuted(device) {
                mutedAny = true
            } else {
                ClamperlLog.audio.error("speaker mute failed for device \(device, privacy: .public)")
            }
        }
        return mutedAny
    }

    private nonisolated static func builtInSpeakers() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.filter(isBuiltInSpeaker)
    }

    // apple silicon has a separate speaker device (stream terminal is a speaker); intel shares one
    // built-in output and flips its data source between 'ispk' and 'hdpn' for headphones
    private nonisolated static func isBuiltInSpeaker(_ device: AudioObjectID) -> Bool {
        guard uint32(device, kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal)
            == kAudioDeviceTransportTypeBuiltIn else { return false }
        if let source = uint32(device, kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput) {
            return source == 0x6973_706B // 'ispk'
        }
        return outputStreams(device).contains {
            uint32($0, kAudioStreamPropertyTerminalType, scope: kAudioObjectPropertyScopeGlobal)
                == kAudioStreamTerminalTypeSpeaker
        }
    }

    private nonisolated static func outputStreams(_ device: AudioObjectID) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return [] }
        return streams
    }

    private nonisolated static func isMuted(_ device: AudioObjectID) -> Bool? {
        uint32(device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput).map { $0 != 0 }
    }

    private nonisolated static func setMuted(_ device: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 1
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    private nonisolated static func uint32(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope
    ) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}

import AppKit
import CoreAudio

nonisolated struct MicUser: Equatable {
    var bundleID: String
    var name: String
}

protocol MicrophoneSource {
    func currentUsers() -> [MicUser]
}

/// Lists the apps recording from a microphone. It never opens the microphone, so it needs no permission.
struct MicrophoneUse: MicrophoneSource {
    /// Siri's listener is always on, so it says nothing about a call.
    private static let alwaysListening: Set<String> = ["com.apple.CoreSpeech"]

    func currentUsers() -> [MicUser] {
        processes().compactMap { process in
            guard number(process, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            let bundleID = bundleID(of: process)
            guard !bundleID.isEmpty, !Self.alwaysListening.contains(bundleID) else { return nil }
            let pid = pid_t(bitPattern: number(process, kAudioProcessPropertyPID))
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName
            return MicUser(bundleID: bundleID, name: name ?? bundleID)
        }
    }

    private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func processes() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        let stride = MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / stride))
    }

    private func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }

    private func bundleID(of process: AudioObjectID) -> String {
        var address = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return "" }
        return value?.takeRetainedValue() as String? ?? ""
    }
}

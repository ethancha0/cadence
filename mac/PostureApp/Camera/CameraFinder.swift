import AVFoundation
import CoreAudio
import IOKit

nonisolated struct CameraInfo: Equatable {
    enum Connection { case builtIn, wired, other }
    var name: String
    var connection: Connection
    var isPhone: Bool
    /// How AVFoundation finds this camera again.
    var id = ""
}

protocol CameraSource {
    func usableCamera() -> CameraInfo?
}

/// Looks for a camera that could see you. It only lists cameras and never turns one on.
final class CameraFinder: CameraSource {
    // Kept alive because macOS updates its device list as cameras come and go.
    private let discovery = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.builtInWideAngleCamera, .external],
        mediaType: .video,
        position: .unspecified
    )

    func usableCamera() -> CameraInfo? {
        let cameras = discovery.devices.map { device in
            CameraInfo(
                name: device.localizedName,
                connection: Self.connection(device.transportType),
                isPhone: device.isContinuityCamera,
                id: device.uniqueID
            )
        }
        return Self.pick(from: cameras, isLidClosed: Self.isLidClosed)
    }

    /// Prefers a plugged-in webcam. Skips iPhones, which appear whenever they are nearby even in a
    /// pocket, and virtual cameras, which have no lens.
    nonisolated static func pick(from cameras: [CameraInfo], isLidClosed: Bool) -> CameraInfo? {
        let real = cameras.filter { !$0.isPhone }
        return real.first { $0.connection == .wired }
            ?? (isLidClosed ? nil : real.first { $0.connection == .builtIn })
    }

    private static func connection(_ transportType: Int32) -> CameraInfo.Connection {
        switch UInt32(bitPattern: transportType) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt: .wired
        default: .other
        }
    }

    /// Always false on a Mac without a lid.
    private static var isLidClosed: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let state = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool ?? false
    }
}

import CoreGraphics
import Foundation
import IOKit.pwr_mgt

protocol PresenceSource {
    func read(now: Date) -> PresenceReading
}

/// Reads presence from macOS. Needs no permissions: it sees when input happened, never what it was.
struct PresenceMonitor: PresenceSource {
    func read(now: Date) -> PresenceReading {
        PresenceReading(
            isAvailable: isUnlockedAndOnScreen && CGDisplayIsAsleep(CGMainDisplayID()) == 0,
            lastInput: now.addingTimeInterval(-Self.secondsSinceInput),
            isWatching: Self.isDisplayHeldAwake
        )
    }

    static var secondsSinceInput: TimeInterval {
        // ~0 is kCGAnyInputEventType, which Swift doesn't import.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    private var isUnlockedAndOnScreen: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        let isLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        let isOnScreen = session[kCGSessionOnConsoleKey as String] as? Bool ?? true
        return isOnScreen && !isLocked
    }

    private static var isDisplayHeldAwake: Bool {
        var assertions: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
              let byProcess = assertions?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return false }
        return byProcess.values.joined().contains(where: isVideoLike)
    }

    nonisolated static func isVideoLike(_ assertion: [String: Any]) -> Bool {
        let type = assertion["AssertType"] as? String
        // caffeinate holds the display awake with nobody there.
        return ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains(type)
            && assertion["Process Name"] as? String != "caffeinate"
    }
}

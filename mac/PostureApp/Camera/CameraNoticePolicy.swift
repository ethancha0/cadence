import Foundation

/// Decides when to say there's no camera: once when a session starts without one, and once each
/// time you lose the one you had.
nonisolated struct CameraNoticePolicy {
    /// Coming back after this long starts a new session. Shorter breaks don't repeat the notice.
    static let newSessionAfter: TimeInterval = 30 * 60
    /// Closing the lid reshuffles displays and cameras, so wait for things to settle.
    static let settle: TimeInterval = 8

    private var isSessionStarting = true
    private var hasLostCamera = false
    private var hadCamera = false
    private var missingSince: Date?

    mutating func shouldNotify(
        hasCamera: Bool, isPresent: Bool, returnedAfter: TimeInterval?, now: Date
    ) -> Bool {
        if let returnedAfter, returnedAfter >= Self.newSessionAfter { isSessionStarting = true }

        if hasCamera {
            hadCamera = true
            hasLostCamera = false
            missingSince = nil
            if isPresent { isSessionStarting = false }
            return false
        }

        if hadCamera { hasLostCamera = true }
        hadCamera = false
        let since = missingSince ?? now
        missingSince = since

        guard isPresent, isSessionStarting || hasLostCamera,
              now.timeIntervalSince(since) >= Self.settle
        else { return false }
        isSessionStarting = false
        hasLostCamera = false
        return true
    }
}

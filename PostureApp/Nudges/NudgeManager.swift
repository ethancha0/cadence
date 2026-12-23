import Foundation

/// The only place that decides whether the app may interrupt you.
nonisolated struct NudgeManager {
    enum Hold: Equatable {
        case paused(until: Date)
        case microphone(MicUser)
    }

    /// Wait this long after the microphone goes quiet, so a nudge doesn't land mid-reconnect.
    static let settle: TimeInterval = 10
    /// After a mouth nudge, the next one waits this long.
    static let mouthQuiet: TimeInterval = 10 * 60
    /// Keeps two kinds of nudge from landing on top of each other.
    static let spacing: TimeInterval = 15

    var pausedUntil: Date?
    var ignoredMicApps: Set<String> = []
    private var lastMicUse: (user: MicUser, at: Date)?
    private var lastWalkNudge: Date?
    private var lastMouthNudge: Date?

    mutating func update(micUsers: [MicUser], now: Date) {
        if let user = micUsers.first(where: { !ignoredMicApps.contains($0.bundleID) }) {
            lastMicUse = (user, now)
        }
        if let until = pausedUntil, now >= until { pausedUntil = nil }
    }

    func hold(now: Date) -> Hold? {
        if let until = pausedUntil, now < until { return .paused(until: until) }
        if let last = lastMicUse,
           !ignoredMicApps.contains(last.user.bundleID),
           now.timeIntervalSince(last.at) < Self.settle {
            return .microphone(last.user)
        }
        return nil
    }

    func allowsWalkNudge(now: Date) -> Bool {
        hold(now: now) == nil && Self.hasPassed(Self.spacing, since: lastMouthNudge, now: now)
    }

    func allowsMouthNudge(now: Date) -> Bool {
        hold(now: now) == nil
            && Self.hasPassed(Self.mouthQuiet, since: lastMouthNudge, now: now)
            && Self.hasPassed(Self.spacing, since: lastWalkNudge, now: now)
    }

    mutating func walkNudgeShown(now: Date) { lastWalkNudge = now }
    mutating func mouthNudgeShown(now: Date) { lastMouthNudge = now }

    private static func hasPassed(_ wait: TimeInterval, since last: Date?, now: Date) -> Bool {
        last.map { now.timeIntervalSince($0) >= wait } ?? true
    }
}

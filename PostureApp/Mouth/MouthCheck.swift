import Foundation

/// Decides when to look at your mouth, and whether what it saw is worth flagging. Pure logic.
nonisolated struct MouthCheck {
    struct Rules {
        var every: TimeInterval = 30
        /// A second look has to agree, so a yawn or a word doesn't count.
        var confirmAfter: TimeInterval = 10
        // Halfway between Ethan's samples from 2026-12-23. Gap: up to 0.007 closed, from 0.028 open.
        // Movement: up to 0.007 when held open, from 0.017 talking.
        var openGap = 0.017
        var stillMovement = 0.0115
    }

    enum Look { case first, confirming }

    var rules = Rules()
    private var lastLook: Date?
    private var suspectedAt: Date?

    /// Call on every tick. Returns the kind of look to take now, if any.
    mutating func lookDue(now: Date) -> Look? {
        if let suspected = suspectedAt {
            guard now.timeIntervalSince(suspected) >= rules.confirmAfter else { return nil }
            suspectedAt = nil
            lastLook = now
            return .confirming
        }
        // The first look waits too, so the camera has time to adjust to the light.
        guard let last = lastLook else {
            lastLook = now
            return nil
        }
        guard now.timeIntervalSince(last) >= rules.every else { return nil }
        lastLook = now
        return .first
    }

    /// Returns true when it should be flagged.
    mutating func finished(_ look: Look, burst: Burst?) -> Bool {
        guard let burst, isOpen(burst) else { return false }
        if look == .first { suspectedAt = lastLook }
        return look == .confirming
    }

    /// Open and still. A moving gap is talking, chewing or yawning.
    func isOpen(_ burst: Burst) -> Bool {
        burst.mouthGap >= rules.openGap && burst.mouthMovement <= rules.stillMovement
    }

    /// Forget anything half-seen, for when looking stops.
    mutating func reset() {
        lastLook = nil
        suspectedAt = nil
    }
}

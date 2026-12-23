import Foundation

/// What the Mac can tell us about whether someone is at it right now.
nonisolated struct PresenceReading: Equatable {
    /// False while the Mac is locked, its display is asleep, or another user is on screen.
    var isAvailable: Bool
    var lastInput: Date
    /// An app is keeping the display awake, which usually means a video or a call.
    var isWatching: Bool
}

/// Counts time at the Mac and decides when a walk is due. Pure logic: it never reads the clock,
/// the keyboard or the camera itself, so every rule can be tested.
nonisolated struct WalkTimer {
    struct Rules: Equatable {
        var interval: TimeInterval = 45 * 60
        /// Being away this long resets the walk countdown, whether or not you were prompted.
        var resetAfterAway: TimeInterval = 5 * 60
        /// Being away this long ends the session. A walk or a short break doesn't.
        var sessionEndsAfterAway: TimeInterval = CameraNoticePolicy.newSessionAfter
        /// How long the screen stays dimmed after choosing "walk".
        var walkLength: TimeInterval = 5 * 60
        /// Cancelling a walk still counts it if you were away this long.
        var walkCountsAfter: TimeInterval = 3 * 60
        /// You still count as present for this long after the last sign of you.
        var presentWithin: TimeInterval = 2 * 60
        /// The last length repeats, so you can always put a walk off.
        var snoozes: [TimeInterval] = [5 * 60, 3 * 60, 60]
        /// A longer gap between ticks means the Mac was asleep.
        var longestTickGap: TimeInterval = 60
    }

    enum Phase: Equatable {
        case counting
        case due
        case prompting
        case snoozed(until: Date)
        case walking(until: Date)
    }

    enum Outcome: String {
        /// Finished the walk, or cancelled it after being away long enough.
        case walked
        /// Reset the session by hand.
        case restarted
        /// Was prompted, didn't choose "walk", but left for long enough anyway.
        case steppedAway
    }

    enum Event: Equatable {
        case becameDue
        /// The outcome is nil when no prompt had been shown.
        case reset(Outcome?)
    }

    struct TickResult: Equatable {
        /// Time at the Mac to add to today's total.
        var active: TimeInterval = 0
        var event: Event?
        /// Set on the tick when you come back: how long you were gone.
        var returnedAfter: TimeInterval?
    }

    var rules: Rules
    private(set) var phase: Phase = .counting
    private(set) var activeTime: TimeInterval = 0
    /// Time at the Mac since you last came back from a long break. Unlike `activeTime`, it keeps going once a walk is
    /// due, and carries on after the walk.
    private(set) var sessionTime: TimeInterval = 0
    /// Paused by hand. Lasts until you resume, reset, or take a break.
    private(set) var isPaused = false
    private(set) var snoozesUsed = 0
    private(set) var isPresent = false
    private var hasPrompted = false
    private var hasWalkedEnough = false
    private var lastTick: Date
    private var lastSeen: Date

    init(rules: Rules = Rules(), now: Date) {
        self.rules = rules
        lastTick = now
        lastSeen = now
    }

    var timeLeft: TimeInterval { max(0, rules.interval - activeTime) }
    var nextSnooze: TimeInterval { rules.snoozes[min(snoozesUsed, rules.snoozes.count - 1)] }
    /// Only prompt someone who is there to see it.
    var isReadyToPrompt: Bool { phase == .due && isPresent && !isPaused }

    mutating func tick(_ reading: PresenceReading, now: Date) -> TickResult {
        let gap = max(0, now.timeIntervalSince(lastTick))
        lastTick = now
        let slept = gap > rules.longestTickGap
        let previouslySeen = lastSeen
        let wasPresent = isPresent

        updateLastSeen(reading, now: now)
        isPresent = reading.isAvailable && now.timeIntervalSince(lastSeen) < rules.presentWithin

        // Idle time can't be trusted across sleep, so count the whole gap as time away.
        let absence = slept
            ? now.timeIntervalSince(previouslySeen)
            : max(lastSeen.timeIntervalSince(previouslySeen), now.timeIntervalSince(lastSeen))

        var result = TickResult()
        if isPresent, !wasPresent || slept { result.returnedAfter = absence }
        if absence >= rules.sessionEndsAfterAway { sessionTime = 0 }

        if case .walking(let until) = phase {
            if absence >= rules.walkCountsAfter { hasWalkedEnough = true }
            if now >= until { result.event = reset(.walked) }
            return result
        }
        if isPresent, !slept { result.active = gap }

        if absence >= rules.resetAfterAway {
            result.event = reset(hasPrompted ? .steppedAway : nil)
            return result
        }
        if isPaused { return result }
        sessionTime += result.active

        switch phase {
        case .counting:
            activeTime += result.active
            if activeTime >= rules.interval {
                phase = .due
                result.event = .becameDue
            }
        case .snoozed(let until) where now >= until:
            phase = .due
            result.event = .becameDue
        default:
            break
        }
        return result
    }

    // MARK: Actions

    mutating func makeDue() {
        if case .walking = phase { return }
        guard phase != .prompting else { return }
        isPaused = false
        phase = .due
    }

    mutating func togglePause() {
        if case .walking = phase { return }
        withdrawPrompt()
        isPaused.toggle()
    }

    mutating func promptShown(now: Date) {
        phase = .prompting
        hasPrompted = true
        lastSeen = max(lastSeen, now)
    }

    /// Takes the prompt back without costing a snooze, for example when a call starts.
    mutating func withdrawPrompt() {
        guard phase == .prompting else { return }
        phase = .due
    }

    mutating func snooze(now: Date) {
        guard phase == .prompting else { return }
        phase = .snoozed(until: now.addingTimeInterval(nextSnooze))
        snoozesUsed += 1
        lastSeen = max(lastSeen, now)
    }

    mutating func walk(now: Date) {
        guard phase == .prompting else { return }
        phase = .walking(until: now.addingTimeInterval(rules.walkLength))
        hasWalkedEnough = false
        lastSeen = max(lastSeen, now)
    }

    /// Coming back early. If you weren't away long enough, this works like a snooze, so the nudge
    /// doesn't return straight away.
    mutating func cancelWalk(now: Date) -> Event? {
        guard case .walking = phase else { return nil }
        // The latest absence may not have been seen by a tick yet.
        if hasWalkedEnough || now.timeIntervalSince(lastSeen) >= rules.walkCountsAfter {
            lastSeen = now
            return reset(.walked)
        }
        phase = .snoozed(until: now.addingTimeInterval(nextSnooze))
        snoozesUsed += 1
        lastSeen = max(lastSeen, now)
        return nil
    }

    /// Starts a new session by hand, for a break the app missed.
    mutating func restart(now: Date) -> Event? {
        lastSeen = max(lastSeen, now)
        sessionTime = 0
        return reset(hasPrompted ? .restarted : nil)
    }

    // MARK: Private

    private mutating func updateLastSeen(_ reading: PresenceReading, now: Date) {
        guard reading.isAvailable else { return }
        lastSeen = max(lastSeen, min(reading.lastInput, now))
        // After you choose "walk", a video left playing must not hide the fact that you got up.
        if case .walking = phase { return }
        if reading.isWatching { lastSeen = now }
    }

    private mutating func reset(_ outcome: Outcome?) -> Event? {
        isPaused = false
        guard phase != .counting || activeTime > 0 else { return nil }
        phase = .counting
        activeTime = 0
        snoozesUsed = 0
        hasPrompted = false
        return .reset(outcome)
    }
}

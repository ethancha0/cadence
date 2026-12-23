import Foundation
import Testing
@testable import PostureApp

/// Drives a WalkTimer through simulated time in 5-second ticks.
struct TimerDriver {
    var now = Date(timeIntervalSinceReferenceDate: 0)
    var timer: WalkTimer
    var lastInput: Date
    var events: [WalkTimer.Event] = []
    var active: TimeInterval = 0
    var returns: [TimeInterval] = []

    init(rules: WalkTimer.Rules = .init()) {
        timer = WalkTimer(rules: rules, now: now)
        lastInput = now
    }

    enum Activity { case typing, watching, idle, locked, idleWithVideo }

    mutating func run(_ minutes: Double, _ activity: Activity) {
        for _ in 0..<Int(minutes * 12) { step(5, activity) }
    }

    mutating func step(_ seconds: TimeInterval, _ activity: Activity) {
        now += seconds
        if activity == .typing { lastInput = now }
        let result = timer.tick(
            PresenceReading(
                isAvailable: activity != .locked, lastInput: lastInput,
                isWatching: activity == .watching || activity == .idleWithVideo
            ), now: now
        )
        active += result.active
        if let event = result.event { events.append(event) }
        if let away = result.returnedAfter { returns.append(away) }
    }

    /// Works until a walk is due, then shows the prompt.
    static func prompting() -> TimerDriver {
        var driver = TimerDriver()
        driver.run(45, .typing)
        driver.timer.promptShown(now: driver.now)
        driver.events = []
        return driver
    }
}

struct WalkTimerTests {
    @Test func dueAfter45MinutesOfUse() {
        var d = TimerDriver()
        d.run(44.9, .typing)
        #expect(d.timer.phase == .counting)
        d.run(0.2, .typing)
        #expect(d.timer.phase == .due)
        #expect(d.events == [.becameDue])
        #expect(d.timer.isReadyToPrompt)
    }

    @Test func watchingAVideoCounts() {
        var d = TimerDriver()
        d.run(45, .watching)
        #expect(d.timer.phase == .due)
    }

    @Test func shortBreakPausesButKeepsTheCount() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.run(4, .idle)
        d.run(1, .typing)
        #expect(d.timer.activeTime > 20 * 60)
        #expect(d.timer.activeTime < 24 * 60)
        #expect(d.events.isEmpty)
    }

    @Test(arguments: [TimerDriver.Activity.idle, .locked])
    func fiveMinutesAwayResets(_ away: TimerDriver.Activity) {
        var d = TimerDriver()
        d.run(20, .typing)
        d.run(5, away)
        #expect(d.timer.activeTime == 0)
        #expect(d.events == [.reset(nil)])
        d.run(30, away)
        #expect(d.events.count == 1)
    }

    @Test func sleepingResetsEvenIfIdleTimeLooksRecent() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.step(600, .typing)
        #expect(d.timer.activeTime == 0)
        #expect(d.active == 20 * 60)
        #expect(d.returns.last == 600)
    }

    @Test func shortSleepKeepsTheCount() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.step(120, .typing)
        #expect(d.timer.activeTime == 20 * 60)
    }

    @Test func snoozesShrinkAndTheLastRepeats() {
        var d = TimerDriver.prompting()
        for minutes in [5.0, 3, 1, 1, 1] {
            #expect(d.timer.nextSnooze == minutes * 60)
            d.timer.snooze(now: d.now)
            d.run(minutes - 0.25, .typing)
            #expect(d.timer.phase != .due)
            d.run(0.25, .typing)
            #expect(d.timer.phase == .due)
            d.timer.promptShown(now: d.now)
        }
    }

    @Test func aFinishedWalkResetsTheTimer() {
        var d = TimerDriver.prompting()
        d.timer.walk(now: d.now)
        d.run(4.75, .idle)
        #expect(d.events.isEmpty)
        d.run(0.25, .idle)
        #expect(d.events == [.reset(.walked)])
        #expect(d.timer.activeTime == 0)
        #expect(d.timer.snoozesUsed == 0)
    }

    @Test func comingBackEarlyDoesNotEndTheCountdown() {
        var d = TimerDriver.prompting()
        let active = d.active
        d.timer.walk(now: d.now)
        d.run(2, .idle)
        d.run(2.75, .typing)
        guard case .walking = d.timer.phase else { Issue.record("walk ended early"); return }
        #expect(d.active == active)
        d.run(0.25, .typing)
        #expect(d.events == [.reset(.walked)])
    }

    @Test func cancellingAShortWalkActsLikeASnooze() {
        var d = TimerDriver.prompting()
        d.timer.walk(now: d.now)
        d.run(1, .typing)
        #expect(d.timer.cancelWalk(now: d.now) == nil)
        #expect(d.timer.snoozesUsed == 1)
        d.run(4.75, .typing)
        #expect(d.events.isEmpty)
        d.run(0.25, .typing)
        #expect(d.events == [.becameDue])
    }

    @Test(arguments: [TimerDriver.Activity.idle, .idleWithVideo, .locked])
    func cancellingAfterThreeMinutesAwayStillCounts(_ away: TimerDriver.Activity) {
        var d = TimerDriver.prompting()
        d.timer.walk(now: d.now)
        d.run(3.1, away)
        d.run(0.1, .typing)
        #expect(d.timer.cancelWalk(now: d.now) == .reset(.walked))
        #expect(d.timer.phase == .counting)
    }

    @Test func aWalkEndsAcrossSleep() {
        var d = TimerDriver.prompting()
        d.timer.walk(now: d.now)
        d.step(20 * 60, .typing)
        #expect(d.events == [.reset(.walked)])
        #expect(d.timer.activeTime == 0)
    }

    @Test func resettingStartsANewSessionFromAnyState() {
        var d = TimerDriver()
        d.run(30, .typing)
        #expect(d.timer.restart(now: d.now) == .reset(nil))
        #expect(d.timer.activeTime == 0)
        #expect(d.timer.sessionTime == 0)
        d.run(44.9, .typing)
        #expect(d.timer.phase == .counting)

        var prompted = TimerDriver.prompting()
        prompted.timer.snooze(now: prompted.now)
        #expect(prompted.timer.restart(now: prompted.now) == .reset(.restarted))
        #expect(prompted.timer.phase == .counting)
        #expect(prompted.timer.nextSnooze == 5 * 60)
    }

    @Test func leavingWithoutAnsweringEndsThePrompt() {
        var d = TimerDriver.prompting()
        d.run(5.1, .idle)
        #expect(d.events == [.reset(.steppedAway)])
    }

    @Test func ignoringThePromptToKeepWatchingIsNotABreak() {
        var d = TimerDriver.prompting()
        d.run(20, .watching)
        #expect(d.timer.phase == .prompting)
        #expect(d.events.isEmpty)
    }

    @Test func withdrawingCostsNoSnooze() {
        var d = TimerDriver.prompting()
        d.timer.withdrawPrompt()
        #expect(d.timer.phase == .due)
        #expect(d.timer.snoozesUsed == 0)
    }

    @Test func theSessionKeepsCountingOnceAWalkIsDue() {
        var d = TimerDriver.prompting()
        d.run(10, .typing)
        #expect(d.timer.sessionTime == 55 * 60)
        #expect(d.timer.activeTime == 45 * 60)
        d.timer.snooze(now: d.now)
        d.run(3, .typing)
        #expect(d.timer.sessionTime == 58 * 60)
    }

    @Test func onlyALongBreakEndsTheSession() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.run(10, .idle)
        #expect(d.timer.activeTime == 0)
        d.run(10, .typing)
        let session = d.timer.sessionTime
        #expect(session >= 30 * 60)
        d.run(29, .idle)
        #expect(d.timer.sessionTime >= session)
        d.run(1.1, .idle)
        #expect(d.timer.sessionTime == 0)
    }

    @Test func aWalkDoesNotEndTheSession() {
        var d = TimerDriver.prompting()
        d.timer.walk(now: d.now)
        d.run(5, .idle)
        #expect(d.events == [.reset(.walked)])
        #expect(d.timer.activeTime == 0)
        #expect(d.timer.sessionTime == 45 * 60)
    }

    @Test func closingTheLidForLongEndsTheSession() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.step(29 * 60, .typing)
        #expect(d.timer.sessionTime == 20 * 60)
        d.step(31 * 60, .typing)
        #expect(d.timer.sessionTime == 0)
        d.run(1, .typing)
        #expect(d.timer.sessionTime == 60)
    }

    @Test func pausingStopsTheClockUntilResumed() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.timer.togglePause()
        d.run(60, .typing)
        #expect(d.timer.sessionTime == 20 * 60)
        #expect(d.timer.phase == .counting)
        // It's still time at the Mac today.
        #expect(d.active == 80 * 60)
        d.timer.togglePause()
        d.run(25, .typing)
        #expect(d.timer.phase == .due)
    }

    @Test func aBreakEndsAForgottenPause() {
        var d = TimerDriver()
        d.run(20, .typing)
        d.timer.togglePause()
        d.run(5.1, .idle)
        #expect(!d.timer.isPaused)
        d.run(1, .typing)
        #expect(d.timer.sessionTime > 0)
    }

    @Test func aPauseHoldsADueWalk() {
        var d = TimerDriver.prompting()
        d.timer.togglePause()
        #expect(d.timer.phase == .due)
        #expect(!d.timer.isReadyToPrompt)
        d.timer.togglePause()
        #expect(d.timer.isReadyToPrompt)
    }

    @Test func nobodyThereMeansNoPrompt() {
        var d = TimerDriver()
        d.run(45, .typing)
        d.run(2.5, .idle)
        #expect(d.timer.phase == .due)
        #expect(!d.timer.isReadyToPrompt)
    }
}

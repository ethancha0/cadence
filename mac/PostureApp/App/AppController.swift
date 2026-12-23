import Foundation
import Observation
import os

/// Connects the parts: every few seconds it reads the sensors, advances the walk timer, and asks
/// the nudge manager before showing anything.
@Observable
final class AppController {
    static let tickInterval: TimeInterval = 5
    static let pauseLength: TimeInterval = 60 * 60

    private(set) var timer: WalkTimer
    private(set) var hold: NudgeManager.Hold?
    private(set) var camera: CameraInfo?
    private(set) var activeToday: TimeInterval = 0
    private(set) var breaksToday = 0

    var walkMinutes: Int {
        didSet {
            defaults.set(walkMinutes, forKey: Keys.walkMinutes)
            timer.rules.interval = TimeInterval(walkMinutes * 60)
        }
    }

    /// Whether your session time stays beside the notch. Nudges appear there either way.
    var showsSession: Bool {
        didSet {
            defaults.set(showsSession, forKey: Keys.showsSession)
            updateIsland(now: .now)
        }
    }

    /// Whether your calendar, from Cadence, shows in the island.
    var showsSchedule: Bool {
        didSet {
            defaults.set(showsSchedule, forKey: Keys.showsSchedule)
            askForAgenda(now: .now)
            updateIsland(now: .now)
        }
    }
    /// What Cadence last said. Only ever shown: the walk timer and the nudges don't depend on it.
    private(set) var schedule = AgendaFeed.State.signedOut

    var watchesMouth: Bool {
        didSet {
            defaults.set(watchesMouth, forKey: Keys.watchesMouth)
            if !watchesMouth { stopWatching() }
        }
    }
    /// Off means none are taken, not just that none are kept.
    var takesPhotos: Bool { didSet { defaults.set(takesPhotos, forKey: Keys.takesPhotos) } }
    /// The camera test has the camera to itself, and posing for it shouldn't nudge.
    @ObservationIgnored var isCameraTestOpen = false {
        didSet { if isCameraTestOpen { stopWatching() } }
    }
    private(set) var cameraState = CameraWatchState.off

    private enum Keys {
        static let watchesMouth = "watchesMouth"
        static let takesPhotos = "takesPhotos"
        static let showsSession = "showsSession"
        static let showsSchedule = "showsSchedule"
        static let walkMinutes = "walkMinutes"
        static let ignoredMicApps = "ignoredMicApps"
    }

    @ObservationIgnored private var nudges = NudgeManager()
    @ObservationIgnored private var mouth = MouthCheck()
    @ObservationIgnored private var agendaFeed = AgendaFeed()
    /// The mouth nudge on screen. The flag is nil when it's only a preview.
    @ObservationIgnored private var mouthNudge: (flag: Flag?, photo: Data?)?
    @ObservationIgnored private var lastPhotoCleanup: Date?
    @ObservationIgnored private var cameraNotice = CameraNoticePolicy()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var walkEnd: Task<Void, Never>?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    private let presence: any PresenceSource
    private let microphone: any MicrophoneSource
    private let cameras: any CameraSource
    private let notifier: any CameraNotifying
    private let watch: any CameraWatching
    private let island: any IslandPresenting
    private let walkBreak: any WalkBreakPresenting
    private let agenda: any AgendaSource
    private let store: LogStore?
    private let defaults: UserDefaults

    init(
        presence: any PresenceSource, microphone: any MicrophoneSource, cameras: any CameraSource,
        notifier: any CameraNotifying, watch: any CameraWatching, island: any IslandPresenting,
        walkBreak: any WalkBreakPresenting, agenda: any AgendaSource, store: LogStore?, defaults: UserDefaults = .standard, now: Date = .now
    ) {
        self.presence = presence
        self.microphone = microphone
        self.cameras = cameras
        self.notifier = notifier
        self.watch = watch
        self.island = island
        self.walkBreak = walkBreak
        self.agenda = agenda
        self.store = store
        self.defaults = defaults
        let saved = defaults.integer(forKey: Keys.walkMinutes)
        let minutes = saved > 0 ? saved : 45
        walkMinutes = minutes
        showsSession = defaults.object(forKey: Keys.showsSession) as? Bool ?? true
        showsSchedule = defaults.object(forKey: Keys.showsSchedule) as? Bool ?? true
        watchesMouth = defaults.object(forKey: Keys.watchesMouth) as? Bool ?? true
        takesPhotos = defaults.object(forKey: Keys.takesPhotos) as? Bool ?? true
        timer = WalkTimer(rules: .init(interval: TimeInterval(minutes * 60)), now: now)
        nudges.ignoredMicApps = Set(defaults.stringArray(forKey: Keys.ignoredMicApps) ?? [])
        island.onAction = { [weak self] in self?.perform($0) }
    }

    func start() {
        guard loop == nil else { return }
        // Without this, App Nap can stall a menu bar app's timer for minutes.
        activity = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Walk timer"
        )
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick(now: .now)
                try? await Task.sleep(for: .seconds(Self.tickInterval), tolerance: .seconds(1))
            }
        }
    }

    func stop(now: Date = .now) {
        loop?.cancel()
        watch.use(nil)
        store?.flush(at: now)
    }

    func tick(now: Date) {
        let reading = presence.read(now: now)
        let result = timer.tick(reading, now: now)
        store?.addActive(result.active, at: now)
        handle(result.event, now: now)

        // The camera never affects the walk timer. It only decides whether to send the notice.
        camera = cameras.usableCamera()
        if cameraNotice.shouldNotify(
            hasCamera: camera != nil, isPresent: timer.isPresent,
            returnedAfter: result.returnedAfter, now: now
        ) {
            notifier.notifyNoCamera()
        }

        askForAgenda(now: now)
        nudges.update(micUsers: microphone.currentUsers(), now: now)
        updateWalkNudge(now: now)
        watchMouth(canSeeYou: reading.isAvailable && timer.isPresent, now: now)
        if lastPhotoCleanup.map({ now.timeIntervalSince($0) >= 24 * 60 * 60 }) ?? true {
            lastPhotoCleanup = now
            store?.deleteOldPhotos(now: now)
        }
        activeToday = store?.activeTime(on: now) ?? 0
        breaksToday = store?.breaks(on: now) ?? 0
    }

    // MARK: Actions

    func showWalkNudge(now: Date = .now) {
        timer.makeDue()
        updateWalkNudge(now: now)
    }

    /// Takes a photo and shows the mouth nudge, whatever your mouth is doing. Nothing is logged.
    func showMouthNudge() {
        watch.look(takesPhoto: takesPhotos) { [weak self] look in
            self?.mouthNudge = (nil, look.photo)
            self?.updateIsland(now: .now)
        }
    }

    func togglePause(now: Date = .now) {
        nudges.pausedUntil = nudges.pausedUntil == nil ? now.addingTimeInterval(Self.pauseLength) : nil
        updateWalkNudge(now: now)
    }

    /// Stops and restarts the session clock. Nothing nudges while it's stopped.
    func toggleTimerPause(now: Date = .now) {
        timer.togglePause()
        updateWalkNudge(now: now)
        Log.walk.info("timer paused: \(self.timer.isPaused)")
    }

    func ignoreMicrophone(of user: MicUser, now: Date = .now) {
        nudges.ignoredMicApps.insert(user.bundleID)
        defaults.set(nudges.ignoredMicApps.sorted(), forKey: Keys.ignoredMicApps)
        updateWalkNudge(now: now)
    }

    func chooseWalk(now: Date = .now) {
        timer.walk(now: now)
        guard case .walking(let end) = timer.phase else { return }
        mouthNudge = nil
        stopWatching()
        updateIsland(now: now)
        walkBreak.show(from: now, until: end, onCancel: { [weak self] in self?.cancelWalk() })
        // Tick right as the countdown ends, rather than up to 5 seconds later.
        walkEnd?.cancel()
        walkEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(end.timeIntervalSince(now)))
            if !Task.isCancelled { self?.tick(now: .now) }
        }
        Log.walk.info("chose walk")
    }

    func cancelWalk(now: Date = .now) {
        guard case .walking = timer.phase else { return }
        walkEnd?.cancel()
        let event = timer.cancelWalk(now: now)
        if event == nil { store?.walkCancelled() }
        handle(event, now: now)
        updateIsland(now: now)
        walkBreak.hide()
        Log.walk.info("walk cancelled, counted: \(event != nil)")
    }

    /// For when the app missed that you were away.
    func resetSession(now: Date = .now) {
        walkEnd?.cancel()
        handle(timer.restart(now: now), now: now)
        updateIsland(now: now)
        walkBreak.hide()
        Log.walk.info("session reset by hand")
    }

    func chooseSnooze(now: Date = .now) {
        guard timer.phase == .prompting else { return }
        timer.snooze(now: now)
        store?.snoozed()
        updateIsland(now: now)
        Log.walk.info("snoozed, \(self.timer.snoozesUsed) so far")
    }

    func stats(days: Int, now: Date = .now) -> [DayStats] { store?.stats(days: days, endingOn: now) ?? [] }

    // MARK: Private

    private func perform(_ action: IslandAction) {
        switch action {
        case .walk: chooseWalk()
        case .snooze: chooseSnooze()
        case .reset: resetSession()
        case .togglePause: toggleTimerPause()
        case .fixed: endMouthNudge(.fixed)
        case .wrongCall: endMouthNudge(.wrongCall)
        case .dismissMouth: endMouthNudge(nil)
        }
    }

    private func handle(_ event: WalkTimer.Event?, now: Date) {
        switch event {
        case .becameDue:
            Log.walk.info("walk due")
        case .reset(let outcome):
            if outcome == .walked { walkBreak.finish() }
            if let outcome { store?.promptEnded(outcome, at: now) }
            Log.walk.info("timer reset, outcome: \(outcome?.rawValue ?? "none", privacy: .public)")
        case nil:
            break
        }
    }

    private func updateWalkNudge(now: Date) {
        hold = nudges.hold(now: now)
        if hold != nil {
            mouthNudge = nil
            timer.withdrawPrompt()
        } else if timer.isReadyToPrompt, nudges.allowsWalkNudge(now: now) {
            mouthNudge = nil
            nudges.walkNudgeShown(now: now)
            timer.promptShown(now: now)
            store?.promptShown(at: now)
        }
        updateIsland(now: now)
    }

    // MARK: Schedule

    /// The answer comes later. Until then the last one keeps counting down.
    private func askForAgenda(now: Date) {
        let question = agendaFeed.ask(account: showsSchedule ? agenda.email : nil, isPresent: timer.isPresent, now: now)
        if schedule != agendaFeed.state { schedule = agendaFeed.state }
        guard let question else { return }
        let started = Date.now, account = agenda.email
        agenda.fetch { [weak self] in
            // Dropped if you signed out while it was on its way.
            guard let self, agenda.email == account else { return }
            agendaArrived($0, for: question, now: now + Date.now.timeIntervalSince(started))
        }
    }

    private func agendaArrived(_ agenda: Agenda?, for question: Int, now: Date) {
        agendaFeed.answer(question, agenda, now: now)
        guard schedule != agendaFeed.state else { return }
        schedule = agendaFeed.state
        updateIsland(now: now)
    }

    // MARK: Mouth

    private func watchMouth(canSeeYou: Bool, now: Date) {
        var isWalking = false, isPaused = false
        if case .walking = timer.phase { isWalking = true }
        if case .paused = hold { isPaused = true }
        guard watchesMouth, canSeeYou, !isWalking, !isPaused, !isCameraTestOpen else { return stopWatching() }
        // The camera stays on during calls and between nudges, so its light doesn't blink.
        watch.use(camera)
        cameraState = watch.state
        guard cameraState == .on, nudges.allowsMouthNudge(now: now) else { return mouth.reset() }
        guard let look = mouth.lookDue(now: now) else { return }
        let started = Date.now
        watch.look(takesPhoto: look == .confirming && takesPhotos) { [weak self] in
            self?.finish(look, $0, now: now + Date.now.timeIntervalSince(started))
        }
    }

    private func finish(_ look: MouthCheck.Look, _ seen: CameraLook, now: Date) {
        // A call may have started during the look. Its photo is dropped here.
        nudges.update(micUsers: microphone.currentUsers(), now: now)
        guard nudges.allowsMouthNudge(now: now) else { return mouth.reset() }
        guard mouth.finished(look, burst: seen.burst), let burst = seen.burst else { return }
        let flag = Flag(
            at: now, kind: "mouth", camera: camera?.name ?? "",
            mouthGap: burst.mouthGap, mouthMovement: burst.mouthMovement
        )
        store?.add(flag, photo: seen.photo)
        nudges.mouthNudgeShown(now: now)
        mouthNudge = (flag, seen.photo)
        updateIsland(now: now)
        Log.camera.info("open mouth flagged, gap \(burst.mouthGap), movement \(burst.mouthMovement)")
    }

    private func endMouthNudge(_ response: Flag.Response?) {
        if let response, let flag = mouthNudge?.flag { store?.answer(flag, response) }
        mouthNudge = nil
        updateIsland(now: .now)
    }

    private func stopWatching() {
        watch.use(nil)
        cameraState = watch.state
        mouth.reset()
    }

    private func updateIsland(now: Date) {
        let isPrompting = timer.phase == .prompting
        // The dimmed screen has its own countdown.
        if case .walking = timer.phase { return island.update(nil) }
        let schedule = showsSchedule ? ScheduleText.island(self.schedule, now: now) : nil
        // With session time off, something on your calendar still brings the island out.
        guard showsSession || isPrompting || mouthNudge != nil || schedule?.pill != nil else { return island.update(nil) }
        let nudge: IslandContent.Nudge? = if let mouthNudge {
            .mouth(photo: mouthNudge.photo)
        } else {
            isPrompting ? .walk(snoozeMinutes: Int(timer.nextSnooze / 60)) : nil
        }
        island.update(IslandContent(
            minutes: Int(timer.sessionTime / 60),
            activity: timer.isPaused ? .paused : timer.isPresent ? .counting : .away,
            detail: MenuText.status(
                phase: timer.phase, timeLeft: timer.timeLeft, isPaused: timer.isPaused, hold: hold, now: now
            ),
            nudge: nudge,
            schedule: schedule
        ))
    }
}

import AppKit
import SwiftUI
import Testing
@testable import PostureApp

@MainActor private final class Fakes: PresenceSource, MicrophoneSource, CameraSource, CameraNotifying, IslandPresenting,
    CameraWatching, AgendaSource {
    var isTyping = true
    var lastInput = Date(timeIntervalSinceReferenceDate: 0)
    var micUsers: [MicUser] = []
    var camera: CameraInfo?
    var notices = 0
    var onAction: (IslandAction) -> Void = { _ in }
    var island: IslandContent?
    /// The island, but only while it's nudging.
    var shown: IslandContent? { island?.nudge == nil ? nil : island }
    var cameraInUse: CameraInfo?
    var state: CameraWatchState { cameraInUse == nil ? .off : .on }
    var mouthIsOpen = false
    var looks: [(takesPhoto: Bool, at: Date)] = []
    /// Runs during the next look.
    var duringLook: () -> Void = {}

    func read(now: Date) -> PresenceReading {
        if isTyping { lastInput = now }
        return PresenceReading(isAvailable: true, lastInput: lastInput, isWatching: false)
    }
    func currentUsers() -> [MicUser] { micUsers }
    func usableCamera() -> CameraInfo? { camera }
    func use(_ camera: CameraInfo?) { cameraInUse = camera }
    func look(takesPhoto: Bool, completion: @escaping (CameraLook) -> Void) {
        looks.append((takesPhoto, lastInput))
        duringLook()
        completion(CameraLook(burst: mouthBurst(gap: mouthIsOpen ? 0.03 : 0.002), photo: takesPhoto ? Data([1]) : nil))
    }
    /// Nobody is signed in to Cadence unless a test says so.
    var email: String?
    /// What Cadence answers. Nil when it can't be reached.
    var agenda: Agenda?
    var fetches = 0
    /// Holds answers back until they're sent by hand.
    var holdsAnswers = false
    var waiting: [(Agenda?) -> Void] = []
    func fetch(completion: @escaping (Agenda?) -> Void) {
        fetches += 1
        if holdsAnswers { waiting.append(completion) } else { completion(agenda) }
    }
    func notifyNoCamera() { notices += 1 }
    func update(_ content: IslandContent?) { island = content }
}

@MainActor private final class FakeBreak: WalkBreakPresenting {
    enum State { case hidden, walking, done }
    var state = State.hidden
    var end: Date?
    func show(from start: Date, until end: Date, onCancel: @escaping () -> Void) { state = .walking; self.end = end }
    func finish() { state = .done }
    func hide() { state = .hidden }
}

@MainActor @Suite(.serialized) struct AppControllerTests {
    private let fakes = Fakes()
    private let walkBreak = FakeBreak()
    private let store: LogStore
    private let app: AppController
    // Noon, so simulated hours stay within one day.
    private let start = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0)) + 12 * 3600

    init() throws {
        let suite = "PostureAppTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        store = try LogStore(folder: nil)
        app = AppController(
            presence: fakes, microphone: fakes, cameras: fakes, notifier: fakes, watch: fakes, island: fakes,
            walkBreak: walkBreak, agenda: fakes,
            store: store, defaults: defaults, now: start
        )
    }

    private func run(from: Double, to: Double) {
        for second in stride(from: from * 60 + 5, through: to * 60, by: 5) { app.tick(now: start + second) }
    }

    @Test func walkTimerRunsWithNoCameraAtAll() {
        run(from: 0, to: 45)
        #expect(fakes.notices == 1)
        #expect(app.camera == nil)
        #expect(fakes.shown?.minutes == 45)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 5))
    }

    @Test func losingTheCameraMidwayDoesNotDisturbTheTimer() {
        fakes.camera = CameraInfo(name: "FaceTime HD", connection: .builtIn, isPhone: false)
        run(from: 0, to: 20)
        #expect(fakes.notices == 0)
        fakes.camera = nil
        run(from: 20, to: 44)
        #expect(fakes.notices == 1)
        #expect(fakes.shown == nil)
        run(from: 44, to: 45)
        #expect(fakes.shown != nil)
    }

    @Test func aCallHoldsTheWalkNudgeAndTakesItDown() {
        let zoom = MicUser(bundleID: "us.zoom.xos", name: "Zoom")
        fakes.micUsers = [zoom]
        run(from: 0, to: 46)
        #expect(fakes.shown == nil)
        #expect(app.timer.phase == .due)
        fakes.micUsers = []
        run(from: 46, to: 47)
        #expect(fakes.shown != nil)
        fakes.micUsers = [zoom]
        run(from: 47, to: 48)
        #expect(fakes.shown == nil)
        #expect(app.timer.snoozesUsed == 0)
        #expect(store.prompts().count == 1)
    }

    @Test func aFullCycleIsLogged() throws {
        run(from: 0, to: 45)
        app.chooseSnooze(now: start + 45 * 60)
        #expect(fakes.shown == nil)
        run(from: 45, to: 50)
        #expect(fakes.shown?.minutes == 50)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 3))
        app.chooseWalk(now: start + 50 * 60)
        #expect(walkBreak.state == .walking)
        #expect(fakes.island == nil)
        #expect(walkBreak.end == start + 55 * 60)
        fakes.isTyping = false
        run(from: 50, to: 54)
        #expect(walkBreak.state == .walking)
        run(from: 54, to: 55)
        #expect(walkBreak.state == .done)

        let prompt = try #require(store.prompts().first)
        #expect(store.prompts().count == 1)
        #expect(prompt.snoozes == 1)
        #expect(prompt.stays == 0)
        #expect(prompt.outcome == "walked")
        #expect(prompt.endedAt != nil)
        #expect(app.breaksToday == 1)
        #expect(app.activeToday >= 50 * 60 && app.activeToday <= 52 * 60)
    }

    @Test func cancellingAWalkClearsTheScreenAndWaits() {
        run(from: 0, to: 45)
        app.chooseWalk(now: start + 45 * 60)
        #expect(fakes.shown == nil)
        run(from: 45, to: 46)
        app.cancelWalk(now: start + 46 * 60)
        #expect(walkBreak.state == .hidden)
        run(from: 46, to: 50)
        #expect(fakes.shown == nil)
        #expect(store.prompts().first?.stays == 1)
        run(from: 50, to: 52)
        #expect(fakes.shown != nil)
    }

    @Test func resettingTheSessionClearsTheNudgeAndIsNotABreak() {
        run(from: 0, to: 45)
        #expect(fakes.shown != nil)
        app.resetSession(now: start + 45 * 60)
        #expect(fakes.shown == nil)
        run(from: 45, to: 46)
        #expect(app.breaksToday == 0)
        #expect(app.timer.timeLeft == 44 * 60)
        #expect(store.prompts().first?.outcome == "restarted")
    }

    @Test func pausingHoldsTheWalkNudge() {
        app.togglePause(now: start)
        run(from: 0, to: 59)
        #expect(fakes.shown == nil)
        run(from: 59, to: 61)
        #expect(fakes.shown != nil)
    }

    @Test func theIslandShowsTheSessionAllAlong() {
        app.showsSchedule = false
        run(from: 0, to: 12)
        #expect(fakes.island == IslandContent(minutes: 12, activity: .counting, detail: "Walk in 33 min"))
        fakes.isTyping = false
        run(from: 12, to: 15)
        #expect(fakes.island?.activity == .away)
        // A short break resets the walk countdown but not the session.
        run(from: 15, to: 18)
        #expect(fakes.island?.detail == "Walk in 45 min")
        #expect(fakes.island?.minutes == 13 || fakes.island?.minutes == 14)
        run(from: 18, to: 43)
        #expect(fakes.island?.minutes == 0)
    }

    @Test func hidingTheSessionStillLetsNudgesThrough() {
        app.showsSession = false
        run(from: 0, to: 44)
        #expect(fakes.island == nil)
        run(from: 44, to: 45)
        #expect(fakes.shown != nil)
        app.chooseSnooze(now: start + 45 * 60)
        #expect(fakes.island == nil)
    }

    @Test func pausingFromTheIslandStopsTheClock() {
        run(from: 0, to: 10)
        fakes.onAction(.togglePause)
        #expect(fakes.island?.activity == .paused)
        run(from: 10, to: 70)
        #expect(fakes.island?.minutes == 10)
        #expect(fakes.shown == nil)
        fakes.onAction(.togglePause)
        run(from: 70, to: 75)
        #expect(fakes.island?.minutes == 15)
        fakes.onAction(.reset)
        #expect(fakes.island?.minutes == 0)
    }

    // MARK: Schedule

    /// Starts and ends are minutes from the start of the test.
    private func agenda(_ items: (String, Double, Double)...) -> Agenda {
        Agenda(items: items.map { .init(id: $0.0, title: $0.0, start: start + $0.1 * 60, end: start + $0.2 * 60) })
    }

    @Test func theCalendarCountsDownBesideTheNotch() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("LeetCode", 20, 40))
        run(from: 0, to: 9)
        #expect(fakes.island?.pill == "9m")
        #expect(fakes.island?.schedule?.pill == nil)
        run(from: 9, to: 12)
        #expect(fakes.island?.pill == "in 8m")
        run(from: 12, to: 20)
        #expect(fakes.island?.pill == "20m left")
        #expect(fakes.island?.schedule?.title == "LeetCode")
        // Session time is still there for the hover view.
        #expect(fakes.island?.minutes == 20)
        run(from: 20, to: 40)
        #expect(fakes.island?.pill == "40m")
    }

    @Test func asksOnceAMinuteAndOnlyWhileYouAreThere() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda()
        run(from: 0, to: 10)
        #expect(fakes.fetches == 10)
        fakes.isTyping = false
        run(from: 10, to: 12)
        let before = fakes.fetches
        run(from: 12, to: 20)
        #expect(fakes.fetches == before)
        fakes.isTyping = true
        app.tick(now: start + 20 * 60 + 5)
        #expect(fakes.fetches == before + 1)
    }

    @Test func aDeadConnectionKeepsCountingThenGivesUp() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("Class", 0, 60))
        run(from: 0, to: 1)
        fakes.agenda = nil
        run(from: 1, to: 14)
        #expect(fakes.island?.pill == "46m left")
        run(from: 14, to: 18)
        #expect(fakes.island?.pill == "18m")
        #expect(fakes.island?.schedule?.title == "Can’t reach Cadence")
    }

    @Test func theWalkNudgeTakesOverThePill() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("Class", 0, 90))
        run(from: 0, to: 44)
        #expect(fakes.island?.pill == "46m left")
        run(from: 44, to: 45)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 5))
        #expect(fakes.island?.pill == "45m")
    }

    @Test func theWalkTimerDoesNotWaitForCadence() {
        fakes.email = "me@example.com"
        fakes.holdsAnswers = true
        run(from: 0, to: 45)
        // The first question was never answered, so there's no second.
        #expect(fakes.fetches == 1)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 5))
    }

    @Test func signingOutForgetsTheCalendarEvenIfItsStillOnItsWay() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("Class", 0, 60))
        run(from: 0, to: 1)
        #expect(fakes.island?.pill == "59m left")
        fakes.holdsAnswers = true
        run(from: 1, to: 3)
        fakes.email = nil
        fakes.waiting.last?(fakes.agenda)
        run(from: 3, to: 4)
        #expect(app.schedule == .signedOut)
        #expect(fakes.island?.pill == "4m")
    }

    @Test func switchingCadenceOffStopsAsking() {
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("Class", 0, 60))
        run(from: 0, to: 1)
        app.showsSchedule = false
        let before = fakes.fetches
        run(from: 1, to: 5)
        #expect(fakes.fetches == before)
        #expect(fakes.island?.schedule == nil)
    }

    @Test func withSessionTimeOffOnlySomethingOnShowsTheIsland() {
        app.showsSession = false
        fakes.email = "me@example.com"
        fakes.agenda = agenda(("Class", 20, 30))
        run(from: 0, to: 9)
        #expect(fakes.island == nil)
        run(from: 9, to: 11)
        #expect(fakes.island?.pill == "in 9m")
        run(from: 11, to: 31)
        #expect(fakes.island == nil)
    }

    // MARK: Mouth

    private let builtIn = CameraInfo(name: "FaceTime HD", connection: .builtIn, isPhone: false)

    @Test func anOpenMouthIsFlaggedAfterTwoLooks() throws {
        fakes.camera = builtIn
        fakes.mouthIsOpen = true
        run(from: 0, to: 0.6)
        // One look isn't enough, and takes no photo.
        #expect(fakes.looks.map(\.takesPhoto) == [false])
        #expect(fakes.shown == nil)
        run(from: 0.6, to: 1)
        #expect(fakes.looks.map(\.takesPhoto) == [false, true])
        #expect(fakes.shown?.nudge == .mouth(photo: Data([1])))
        fakes.onAction(.wrongCall)
        #expect(fakes.shown == nil)
        let flag = try #require(store.flags().first)
        #expect(flag.response == "wrongCall")
        #expect(abs(flag.mouthGap - 0.03) < 0.0001)
        // Quiet for 10 minutes, then it can flag again.
        run(from: 1, to: 10)
        #expect(store.flags().count == 1)
        run(from: 10, to: 12.5)
        #expect(store.flags().count == 2)
    }

    @Test func aClosedMouthIsLeftAlone() {
        fakes.camera = builtIn
        run(from: 0, to: 10)
        #expect(fakes.looks.count >= 18)
        #expect(!fakes.looks.contains { $0.takesPhoto })
        #expect(store.flags().isEmpty)
    }

    @Test func callsStopLooksButLeaveTheCameraOn() {
        fakes.camera = builtIn
        fakes.mouthIsOpen = true
        fakes.micUsers = [MicUser(bundleID: "us.zoom.xos", name: "Zoom")]
        run(from: 0, to: 10)
        #expect(fakes.cameraInUse != nil)
        #expect(fakes.looks.isEmpty)
    }

    @Test func aCallThatStartsDuringALookDropsIt() {
        fakes.camera = builtIn
        fakes.mouthIsOpen = true
        fakes.duringLook = { [fakes] in
            if fakes.looks.last?.takesPhoto == true { fakes.micUsers = [MicUser(bundleID: "z", name: "Zoom")] }
        }
        run(from: 0, to: 5)
        #expect(fakes.looks.contains { $0.takesPhoto })
        #expect(store.flags().isEmpty)
        #expect(fakes.shown == nil)
    }

    @Test func theCameraIsOffWhenItShouldBe() {
        fakes.camera = builtIn
        run(from: 0, to: 1)
        #expect(fakes.cameraInUse != nil)

        app.watchesMouth = false
        #expect(fakes.cameraInUse == nil)
        app.watchesMouth = true
        run(from: 1, to: 2)
        #expect(fakes.cameraInUse != nil)

        app.isCameraTestOpen = true
        #expect(fakes.cameraInUse == nil)
        run(from: 2, to: 3)
        #expect(fakes.cameraInUse == nil)
        app.isCameraTestOpen = false

        app.togglePause(now: start + 3 * 60)
        run(from: 3, to: 4)
        #expect(fakes.cameraInUse == nil)
        app.togglePause(now: start + 4 * 60)
        run(from: 4, to: 5)
        #expect(fakes.cameraInUse != nil)

        fakes.isTyping = false
        run(from: 5, to: 7.5)
        #expect(fakes.cameraInUse == nil)
    }

    @Test func theCameraIsOffDuringAWalk() {
        fakes.camera = builtIn
        run(from: 0, to: 45)
        #expect(fakes.cameraInUse != nil)
        app.chooseWalk(now: start + 45 * 60)
        #expect(fakes.cameraInUse == nil)
        run(from: 45, to: 46)
        #expect(fakes.cameraInUse == nil)
    }

    @Test func noPhotosWhenTheyAreOff() {
        fakes.camera = builtIn
        fakes.mouthIsOpen = true
        app.takesPhotos = false
        run(from: 0, to: 1)
        #expect(fakes.shown?.nudge == .mouth(photo: nil))
        #expect(!fakes.looks.contains { $0.takesPhoto })
    }

    @Test func aMouthNudgeNeverBlocksAWalk() {
        fakes.camera = builtIn
        run(from: 0, to: 44)
        fakes.mouthIsOpen = true
        // Nobody dismisses the mouth nudge here, and the walk still comes through.
        run(from: 44, to: 46)
        #expect(store.flags().count == 1)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 5))
    }

    @Test func aMouthNudgeOverAWaitingWalkGivesItBack() {
        fakes.camera = builtIn
        run(from: 0, to: 45)
        fakes.mouthIsOpen = true
        run(from: 45, to: 47)
        #expect(fakes.shown?.nudge?.kind == .mouth)
        fakes.onAction(.dismissMouth)
        #expect(fakes.shown?.nudge == .walk(snoozeMinutes: 5))
        #expect(store.flags().first?.response == nil)
    }

    @Test func activeTimeAddsUpPerDay() throws {
        store.addActive(30, at: start)
        #expect(store.activeTime(on: start) == 30)
        store.flush(at: start)
        store.addActive(90, at: start)
        #expect(store.activeTime(on: start) == 120)
        #expect(store.activeTime(on: start + 86400) == 0)
    }
}

@MainActor struct LogStoreTests {
    @Test func theLogIsStillThereAfterReopening() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PostureAppTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date.now
        let first = try LogStore(folder: folder)
        first.promptShown(at: now)
        first.promptEnded(.walked, at: now)
        first.addActive(90, at: now)

        let second = try LogStore(folder: folder)
        #expect(second.prompts().map(\.outcome) == ["walked"])
        #expect(second.activeTime(on: now) == 90)
    }
}

@MainActor struct NotchTests {
    private let notched = NotchGeometry(screenWidth: 2056, notchHeight: 38, sideAreas: (918, 918), menuBarHeight: 39)
    private let plain = NotchGeometry(screenWidth: 2560, notchHeight: 0, sideAreas: nil, menuBarHeight: 24)

    @Test func growsFromTheNotch() {
        #expect(notched.size(.hidden) == CGSize(width: 220, height: 38))
        #expect(notched.size(.compact) == CGSize(width: 360, height: 38))
        #expect(notched.size(.expanded).height == 106)
        #expect(notched.size(.photo).height == 146)
        #expect(notched.size(.scheduled).height == 158)
    }

    @Test func dropsFromTheTopEdgeWithoutANotch() {
        #expect(plain.size(.hidden).height == 0)
        #expect(plain.size(.compact).height == 24)
    }

    @Test func staysCenteredAtTheTopOfItsDisplay() {
        let external = CGRect(x: 2056, y: -200, width: 2560, height: 1440)
        for presentation in [NotchGeometry.Presentation.compact, .expanded] {
            let frame = plain.panelFrame(presentation, in: external)
            #expect(frame.midX == external.midX)
            #expect(frame.maxY == external.maxY)
        }
    }

    /// The window crops the canvas, so anything bigger would be cut off.
    @Test func everySizeFitsOnTheCanvas() {
        for geometry in [notched, plain] {
            for presentation in [NotchGeometry.Presentation.hidden, .compact, .expanded, .scheduled, .photo] {
                let window = geometry.panelFrame(presentation, in: CGRect(x: 0, y: 0, width: 2056, height: 1329))
                #expect(window.width <= NotchGeometry.canvas.width)
                #expect(window.height <= NotchGeometry.canvas.height)
            }
        }
    }

    @Test func neverTakesTheKeyboard() {
        let panel = NotchPanel(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    /// Draws each state offscreen and saves it, so it can be checked without covering the display.
    @Test(arguments: [true, false], ["session", "paused", "nudge", "mouth", "mouth-no-photo", "current", "long", "upcoming", "free", "signed-out"])
    func rendersToAnImage(hasNotch: Bool, state: String) throws {
        let geometry = hasNotch ? notched : plain
        let content = switch state {
        case "session": IslandContent(minutes: 23, activity: .counting, detail: "Walk in 22 min")
        case "paused": IslandContent(minutes: 105, activity: .paused, detail: "Timer paused")
        case "current": IslandContent(minutes: 102, activity: .counting, detail: "Walk in 22 min", schedule: .init(
            pill: "22m left", title: "LeetCode", detail: "Until 2:30 · Next: Dinner at 7:00"
        ))
        case "long": IslandContent(minutes: 754, activity: .paused, detail: "Walk due · waiting, Google Chrome is using the mic", schedule: .init(
            pill: "10h 42m", title: "Introduction to Programming Language Concepts, discussion section 7",
            detail: "Until 12:50 · Next: Office hours with the teaching assistants tomorrow at 11:00"
        ))
        case "upcoming": IslandContent(minutes: 23, activity: .counting, detail: "Walk in 22 min", schedule: .init(
            pill: "in 10m", title: "LeetCode", detail: "Starts in 10m, at 2:00"
        ))
        case "free": IslandContent(minutes: 23, activity: .counting, detail: "Walk in 22 min", schedule: .init(
            title: "Free until 2:00", detail: "Next: LeetCode at 2:00"
        ))
        case "signed-out": IslandContent(minutes: 23, activity: .counting, detail: "Walk in 22 min", schedule: ScheduleText.island(.signedOut, now: .now))
        case "mouth": IslandContent(minutes: 23, activity: .counting, detail: "", nudge: .mouth(photo: try samplePhoto()))
        case "mouth-no-photo": IslandContent(minutes: 23, activity: .counting, detail: "", nudge: .mouth(photo: nil))
        default: IslandContent(minutes: 45, activity: .counting, detail: "Walk due", nudge: .walk(snoozeMinutes: 5))
        }
        let opened: NotchGeometry.Presentation = state.hasPrefix("mouth") ? .photo : content.schedule == nil ? .expanded : .scheduled
        for presentation in [.compact, opened] {
            let model = IslandModel(content: content, geometry: geometry, onAction: { _ in })
            model.presentation = presentation
            try saveImage(
                of: IslandView(model: model).background(.gray),
                size: geometry.panelFrame(presentation, in: CGRect(x: 0, y: 0, width: 2056, height: 1329)).size,
                name: "island-\(hasNotch ? "notch" : "plain")-\(state)-\(presentation)"
            )
        }
    }

    @Test func theWalkRendersToAnImage() throws {
        let steps: [Double?] = [nil] + (0..<12).map { Double($0) / 12 }
        let strip = HStack(spacing: 10) {
            ForEach(steps.indices, id: \.self) { WalkerShape(progress: steps[$0]).frame(width: 64, height: 80) }
        }
        try saveImage(of: strip.foregroundStyle(.green).padding().background(.black), size: CGSize(width: 1000, height: 112), name: "walk")
    }

    /// A made-up picture, never a real one.
    private func samplePhoto() throws -> Data {
        try #require(PhotoMaker().jpeg(try twoColorFrame(), around: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3)))
    }

    private func saveImage(of view: some View, size: CGSize, name: String) throws {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name).png")
        try png.write(to: file)
        print("IMAGE \(file.path)")
    }
}

@MainActor struct WalkBreakTests {
    @Test func dimsOverEverythingAndIgnoresTyping() {
        let panel = WalkBreakPanel(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        #expect(panel.level == .screenSaver)
        #expect(panel.canBecomeKey)
        #expect(!panel.isOpaque)
    }

    @Test(arguments: [false, true]) func rendersToAnImage(isDone: Bool) throws {
        let model = WalkBreakModel(start: .now, end: .now + 299, onCancel: {})
        model.isDone = isDone
        // Stands in for a bright page underneath.
        let page = Text(String(repeating: "Some important work. ", count: 400)).background(.white)
        let host = NSHostingView(rootView: page.overlay { WalkBreakView(model: model) }.background(.white))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appending(path: "break-\(isDone).png"))
    }
}

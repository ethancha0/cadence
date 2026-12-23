import ServiceManagement
import SwiftUI
import os

struct MenuBarMenu: View {
    @Bindable var app: AppController
    let account: CadenceAccount
    @Environment(\.openWindow) private var openWindow
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    private static let intervals: [Int] = {
        #if DEBUG
        [1, 20, 30, 45, 60, 90]
        #else
        [20, 30, 45, 60, 90]
        #endif
    }()

    var body: some View {
        Text(MenuText.status(
            phase: app.timer.phase, timeLeft: app.timer.timeLeft, isPaused: app.timer.isPaused, hold: app.hold, now: .now
        ))
        Text(MenuText.today(active: app.activeToday, breaks: app.breaksToday))
        Text(MenuText.camera(app.camera, app.cameraState))
        if account.isSignedIn, app.showsSchedule { Text(ScheduleText.menu(app.schedule, now: .now)) }
        Button("Stats…") {
            NSApp.activate()
            openWindow(id: StatsView.windowID)
        }
        Divider()
        if case .microphone(let user) = app.hold {
            Button("Don’t wait for \(user.name)") { app.ignoreMicrophone(of: user) }
        }
        Button(isPaused ? "Resume nudges" : "Pause nudges for 1 hour") { app.togglePause() }
        Button(app.timer.isPaused ? "Resume timer" : "Pause timer") { app.toggleTimerPause() }
        Button("Reset session") { app.resetSession() }
        Button("Show walk nudge now") { app.showWalkNudge() }
        Button("Show mouth nudge now") { app.showMouthNudge() }.disabled(app.cameraState != .on)
        Button("Camera test…") {
            NSApp.activate()
            openWindow(id: CameraTestView.windowID)
        }
        Divider()
        Picker("Walk every", selection: $app.walkMinutes) {
            ForEach(Self.intervals, id: \.self) { Text("^[\($0) minute](inflect: true)").tag($0) }
        }
        Toggle("Watch for an open mouth", isOn: $app.watchesMouth)
        Toggle("Take photos for mouth nudges", isOn: $app.takesPhotos).disabled(!app.watchesMouth)
        Toggle("Show session time in the notch", isOn: $app.showsSession)
        Toggle("Show Cadence in the notch", isOn: $app.showsSchedule)
        Toggle("Open at login", isOn: $opensAtLogin)
            .onChange(of: opensAtLogin) { _, isOn in setOpensAtLogin(isOn) }
        Button(account.isSignedIn ? "Cadence account…" : "Sign in to Cadence…") {
            NSApp.activate()
            openWindow(id: SignInView.windowID)
        }
        Divider()
        Button("Quit Posture App") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private var isPaused: Bool {
        if case .paused = app.hold { true } else { false }
    }

    private func setOpensAtLogin(_ isOn: Bool) {
        let service = SMAppService.mainApp
        guard isOn != (service.status == .enabled) else { return }
        do {
            if isOn { try service.register() } else { try service.unregister() }
        } catch {
            Log.walk.error("open at login failed: \(error.localizedDescription, privacy: .public)")
        }
        opensAtLogin = service.status == .enabled
    }
}

nonisolated enum MenuText {
    static func status(
        phase: WalkTimer.Phase, timeLeft: TimeInterval, isPaused: Bool = false, hold: NudgeManager.Hold?, now: Date
    ) -> String {
        if isPaused { return "Timer paused" }
        let walk = switch phase {
        case .counting: "Walk in \(minutes(timeLeft))"
        case .due, .prompting: "Walk due"
        case .snoozed(let until): "Snoozed, \(minutes(until.timeIntervalSince(now))) left"
        case .walking(let until): "Walking, \(minutes(until.timeIntervalSince(now))) left"
        }
        return switch hold {
        case .paused(let until): "\(walk) · paused until \(until.formatted(date: .omitted, time: .shortened))"
        case .microphone(let user): "\(walk) · waiting, \(user.name) is using the mic"
        case nil: walk
        }
    }

    static func today(active: TimeInterval, breaks: Int) -> String {
        let total = Int(active / 60)
        let time = total >= 60 ? "\(total / 60) h \(total % 60) min" : "\(total) min"
        return "Today: \(time) at the Mac, \(breaks) \(breaks == 1 ? "break" : "breaks")"
    }

    static func camera(_ camera: CameraInfo?, _ state: CameraWatchState = .off) -> String {
        guard let camera else { return "No camera: walk timer only" }
        return switch state {
        case .off: "Camera off: \(camera.name)"
        case .starting: "Camera starting: \(camera.name)"
        case .on: "Camera on: \(camera.name)"
        case .notAllowed: "Camera not allowed in System Settings"
        case .failed: "Camera couldn’t start: \(camera.name)"
        }
    }

    private static func minutes(_ seconds: TimeInterval) -> String {
        "\(max(1, Int((seconds / 60).rounded(.up)))) min"
    }
}

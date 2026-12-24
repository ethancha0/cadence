import Foundation
import Testing
@testable import PostureApp

private let t0 = Date(timeIntervalSinceReferenceDate: 0)

struct NudgeManagerTests {
    private let zoom = MicUser(bundleID: "us.zoom.xos", name: "Zoom")

    @Test func waitsForTheMicrophoneThenSettles() {
        var n = NudgeManager()
        n.update(micUsers: [zoom], now: t0)
        #expect(n.hold(now: t0) == .microphone(zoom))
        n.update(micUsers: [], now: t0 + 5)
        #expect(n.hold(now: t0 + 5) == .microphone(zoom))
        #expect(n.hold(now: t0 + 10) == nil)
    }

    @Test func ignoredAppsDoNotHold() {
        var n = NudgeManager()
        n.update(micUsers: [zoom], now: t0)
        n.ignoredMicApps = [zoom.bundleID]
        #expect(n.hold(now: t0) == nil)
        n.update(micUsers: [zoom], now: t0 + 5)
        #expect(n.hold(now: t0 + 5) == nil)
    }

    @Test func pauseEndsByItself() {
        var n = NudgeManager()
        n.pausedUntil = t0 + 60
        #expect(n.hold(now: t0 + 59) == .paused(until: t0 + 60))
        n.update(micUsers: [], now: t0 + 60)
        #expect(n.hold(now: t0 + 60) == nil)
        #expect(n.pausedUntil == nil)
    }
}

struct CameraTests {
    private let builtIn = CameraInfo(name: "FaceTime HD", connection: .builtIn, isPhone: false)
    private let webcam = CameraInfo(name: "Webcam", connection: .wired, isPhone: false)
    private let phone = CameraInfo(name: "iPhone", connection: .other, isPhone: true)
    private let virtual = CameraInfo(name: "OBS", connection: .other, isPhone: false)

    @Test func picksAUsableCamera() {
        #expect(CameraFinder.pick(from: [builtIn, phone], isLidClosed: false) == builtIn)
        #expect(CameraFinder.pick(from: [builtIn, phone, virtual], isLidClosed: true) == nil)
        #expect(CameraFinder.pick(from: [builtIn, webcam], isLidClosed: true) == webcam)
        #expect(CameraFinder.pick(from: [], isLidClosed: false) == nil)
    }

    /// Counts notices over 5-second ticks.
    private func notices(
        _ policy: inout CameraNoticePolicy, camera: Bool, present: Bool = true,
        returnedAfter: TimeInterval? = nil, from start: TimeInterval, ticks: Int = 12
    ) -> Int {
        (0..<ticks).filter { i in
            policy.shouldNotify(
                hasCamera: camera, isPresent: present, returnedAfter: i == 0 ? returnedAfter : nil,
                now: t0 + start + Double(i) * 5
            )
        }.count
    }

    @Test func startingWithoutACameraNotifiesOnce() {
        var p = CameraNoticePolicy()
        #expect(notices(&p, camera: false, from: 0, ticks: 500) == 1)
    }

    @Test func losingTheCameraNotifiesEachTime() {
        var p = CameraNoticePolicy()
        #expect(notices(&p, camera: true, from: 0) == 0)
        #expect(notices(&p, camera: false, from: 60) == 1)
        #expect(notices(&p, camera: true, from: 120) == 0)
        #expect(notices(&p, camera: false, from: 180) == 1)
    }

    @Test func aBriefDropoutIsIgnored() {
        var p = CameraNoticePolicy()
        #expect(notices(&p, camera: true, from: 0) == 0)
        #expect(notices(&p, camera: false, from: 60, ticks: 1) == 0)
        #expect(notices(&p, camera: true, from: 65) == 0)
    }

    @Test func waitsUntilYouAreThere() {
        var p = CameraNoticePolicy()
        #expect(notices(&p, camera: true, from: 0) == 0)
        #expect(notices(&p, camera: false, present: false, from: 60) == 0)
        #expect(notices(&p, camera: false, returnedAfter: 60, from: 120) == 1)
    }

    @Test func onlyALongAbsenceStartsANewSession() {
        var p = CameraNoticePolicy()
        #expect(notices(&p, camera: false, from: 0) == 1)
        #expect(notices(&p, camera: false, returnedAfter: 10 * 60, from: 1000) == 0)
        #expect(notices(&p, camera: false, returnedAfter: 31 * 60, from: 4000) == 1)
    }
}

struct PresenceTests {
    @Test func onlyVideoLikeAssertionsCount() {
        let video: [String: Any] = ["AssertType": "PreventUserIdleDisplaySleep", "Process Name": "Google Chrome"]
        let caffeinate: [String: Any] = ["AssertType": "PreventUserIdleDisplaySleep", "Process Name": "caffeinate"]
        let audio: [String: Any] = ["AssertType": "PreventUserIdleSystemSleep", "Process Name": "coreaudiod"]
        #expect(PresenceMonitor.isVideoLike(video))
        #expect(!PresenceMonitor.isVideoLike(caffeinate))
        #expect(!PresenceMonitor.isVideoLike(audio))
    }
}

struct MenuTextTests {
    @Test func describesEachState() {
        let zoom = NudgeManager.Hold.microphone(MicUser(bundleID: "z", name: "Zoom"))
        #expect(MenuText.status(phase: .counting, timeLeft: 1321, hold: nil, now: t0) == "Walk in 23 min")
        #expect(MenuText.status(phase: .due, timeLeft: 0, hold: zoom, now: t0) == "Walk due · waiting, Zoom is using the mic")
        #expect(MenuText.status(phase: .snoozed(until: t0 + 180), timeLeft: 0, hold: nil, now: t0) == "Snoozed, 3 min left")
        #expect(MenuText.today(active: 7860, breaks: 1) == "Today: 2 h 11 min at the Mac, 1 break")
        #expect(MenuText.camera(nil) == "No camera: walk timer only")
        let camera = CameraInfo(name: "Webcam", connection: .wired, isPhone: false)
        #expect(MenuText.camera(camera, .on) == "Camera on: Webcam")
    }
}

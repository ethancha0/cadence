import AppKit
import AVFoundation
import Observation

/// Runs the camera while the test window is open, and records poses to compare. Never nudges.
@Observable
final class CameraTestModel {
    enum State: Equatable { case off, noCamera, noPermission, starting, running, failed }
    enum Recording: Equatable {
        case countdown(Pose, seconds: Int)
        case measuring(Pose)
        case missed(Pose)
    }

    private(set) var state = State.off
    private(set) var camera: CameraInfo?
    private(set) var reading: FaceReading?
    private(set) var burst: Burst?
    private(set) var analysisMilliseconds: Double?
    private(set) var recording: Recording?
    private(set) var samples: [CameraSample] = []

    @ObservationIgnored private(set) lazy var feed = CameraFeed { [weak self] frame in
        Task { @MainActor in self?.receive(frame) }
    }
    @ObservationIgnored private var recent: [FaceReading?] = []
    /// Tells the app to leave the camera to this window while it's open.
    @ObservationIgnored var onOpenChange: (Bool) -> Void = { _ in }
    @ObservationIgnored private var watch: Task<Void, Never>? {
        didSet { if (oldValue == nil) != (watch == nil) { onOpenChange(watch != nil) } }
    }
    @ObservationIgnored private var recorder: Task<Void, Never>?
    @ObservationIgnored private var runningID: String?
    private let cameras: any CameraSource
    private let presence: any PresenceSource
    private let store: LogStore?

    init(cameras: any CameraSource, presence: any PresenceSource, store: LogStore?) {
        self.cameras = cameras
        self.presence = presence
        self.store = store
        samples = store?.cameraSamples() ?? []
    }

    // MARK: Camera

    func open() {
        guard watch == nil else { return }
        watch = Task { [weak self] in
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                self?.state = .noPermission
                self?.watch = nil
                return
            }
            // Checked every second, so it follows the lid, a webcam being plugged in, and the lock screen.
            while !Task.isCancelled {
                self?.followCamera()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func close() {
        watch?.cancel()
        watch = nil
        stopCamera()
        state = .off
    }

    private func followCamera() {
        camera = cameras.usableCamera()
        guard let camera, presence.read(now: .now).isAvailable else {
            stopCamera()
            state = .noCamera
            return
        }
        guard camera.id != runningID else { return }
        stopCamera()
        runningID = camera.id
        state = .starting
        feed.start(cameraID: camera.id) { [weak self] started in
            Task { @MainActor in
                guard let self, self.runningID == camera.id else { return }
                self.state = started ? .running : .failed
            }
        }
    }

    private func stopCamera() {
        if runningID != nil { feed.stop() }
        runningID = nil
        recorder?.cancel()
        recording = nil
        recent = []
        reading = nil
        burst = nil
    }

    func receive(_ frame: CameraFeed.Frame) {
        guard runningID != nil else { return }
        reading = frame.reading
        recent.append(frame.reading)
        recent = recent.suffix(Burst.frameCount)
        burst = Burst(recent.compactMap(\.self))
        analysisMilliseconds = frame.analysisTime / .milliseconds(1)
    }

    // MARK: Recording

    func record(_ pose: Pose) {
        recorder?.cancel()
        recorder = Task { [weak self] in
            for seconds in [3, 2, 1] {
                self?.recording = .countdown(pose, seconds: seconds)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.recording = .measuring(pose)
            self?.recent = []
            try? await Task.sleep(for: .seconds(Double(Burst.frameCount) * CameraFeed.frameGap + 0.6))
            if !Task.isCancelled { self?.finishRecording(pose) }
        }
    }

    private func finishRecording(_ pose: Pose) {
        guard let burst, let camera else {
            recording = .missed(pose)
            return
        }
        recording = nil
        let sample = CameraSample(pose: pose, camera: camera.name, burst: burst, takenAt: .now)
        store?.add(sample)
        samples.append(sample)
        // So you know it's done without having to look up and break the pose.
        NSSound(named: "Tink")?.play()
    }

    func undoLast() {
        guard let last = currentSamples.last else { return }
        samples.removeAll { $0 === last }
        store?.remove(last)
    }

    #if DEBUG
    /// Shows a camera's results without starting it, for tests.
    func preview(camera: CameraInfo) { self.camera = camera }
    #endif

    // MARK: Results

    var currentSamples: [CameraSample] { samples.filter { $0.camera == camera?.name } }

    func count(_ pose: Pose) -> Int { currentSamples.count { $0.pose == pose.rawValue } }

    var postureResults: [Comparison] {
        [
            compare("Face size", .tall, .slouched) { $0.faceHeight },
            compare("Face position", .tall, .slouched) { $0.facePosition },
            compare("Chin to shoulders", .tall, .slouched) { $0.chinToShoulders },
            compare("Head tilt", .tall, .slouched) { $0.headTilt },
        ]
    }

    var lipGapResult: Comparison { compare("Gap", .mouthClosed, .mouthOpen) { $0.mouthGap } }
    var lipMovementResult: Comparison { compare("Movement", .mouthOpen, .talking) { $0.mouthMovement } }

    private func compare(
        _ title: String, _ first: Pose, _ second: Pose, _ value: (CameraSample) -> Double?
    ) -> Comparison {
        func values(_ pose: Pose) -> [Double] {
            currentSamples.filter { $0.pose == pose.rawValue }.compactMap(value)
        }
        return Comparison(title: title, first: values(first), second: values(second))
    }
}

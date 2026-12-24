import AVFoundation
import os

/// What about 2 seconds of camera showed. The burst is nil when your face wasn't in view.
nonisolated struct CameraLook {
    var burst: Burst?
    var photo: Data?
}

nonisolated enum CameraWatchState { case off, starting, on, notAllowed, failed }

protocol CameraWatching: AnyObject {
    var state: CameraWatchState { get }
    /// Call on every tick. Nil turns the camera off.
    func use(_ camera: CameraInfo?)
    /// Measures one burst. Never calls back if the camera is turned off partway.
    func look(takesPhoto: Bool, completion: @escaping (CameraLook) -> Void)
}

/// Keeps the camera on while you're at the Mac, and ignores it except during a look.
final class CameraWatch: CameraWatching {
    private static let longestLook: Duration = .seconds(4)
    private static let retryAfter: Duration = .seconds(30)

    private(set) var state = CameraWatchState.off
    private lazy var feed = CameraFeed(mode: .idle) { [weak self] frame in
        Task { @MainActor in self?.receive(frame) }
    }
    private var cameraID: String?
    private var frames: [CameraFeed.Frame] = []
    private var completion: ((CameraLook) -> Void)?
    private var timeout: Task<Void, Never>?

    func use(_ camera: CameraInfo?) {
        guard camera?.id != cameraID else { return }
        if cameraID != nil { feed.stop() }
        endLook()
        cameraID = camera?.id
        guard let camera else {
            state = .off
            Log.camera.info("camera off")
            return
        }
        state = .starting
        Task { [weak self] in
            // macOS asks the first time only.
            let isAllowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.cameraID == camera.id else { return }
            guard isAllowed else {
                self.state = .notAllowed
                return
            }
            self.feed.start(cameraID: camera.id) { [weak self] started in
                Task { @MainActor in
                    guard let self, self.cameraID == camera.id else { return }
                    Log.camera.info("camera started: \(started)")
                    if started { self.state = .on } else { self.failed() }
                }
            }
        }
    }

    func look(takesPhoto: Bool, completion: @escaping (CameraLook) -> Void) {
        guard state == .on, self.completion == nil else { return completion(CameraLook()) }
        self.completion = completion
        feed.setMode(takesPhoto ? .measureWithPhotos : .measure)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.longestLook)
            if !Task.isCancelled { self?.finishLook() }
        }
    }

    private func receive(_ frame: CameraFeed.Frame) {
        guard completion != nil else { return }
        frames.append(frame)
        if frames.count >= Burst.frameCount { finishLook() }
    }

    private func finishLook() {
        let completion = completion, burst = Burst(frames.compactMap(\.reading))
        let photo = burst.flatMap { Self.typicalPhoto(in: frames, of: $0) }
        // Frames arrive even with nobody in view, so none at all means the camera has stalled.
        let hasStalled = frames.isEmpty
        endLook()
        if hasStalled { failed() }
        completion?(CameraLook(burst: burst, photo: photo))
    }

    /// Forgets the camera after a while, so the next tick starts it again.
    private func failed() {
        Log.camera.error("camera failed, retrying soon")
        feed.stop()
        state = .failed
        let id = cameraID
        Task { [weak self] in
            try? await Task.sleep(for: Self.retryAfter)
            if let self, self.state == .failed, self.cameraID == id { self.cameraID = nil }
        }
    }

    private func endLook() {
        timeout?.cancel()
        timeout = nil
        completion = nil
        frames = []
        feed.setMode(.idle)
    }

    /// The frame closest to what was measured, rather than one mid-blink or mid-word.
    nonisolated static func typicalPhoto(in frames: [CameraFeed.Frame], of burst: Burst) -> Data? {
        func distance(_ frame: CameraFeed.Frame) -> Double {
            abs((frame.reading?.mouthGap ?? .infinity) - burst.mouthGap)
        }
        return frames.filter { $0.photo != nil }.min { distance($0) < distance($1) }?.photo
    }
}

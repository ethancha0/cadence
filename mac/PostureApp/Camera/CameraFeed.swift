import AVFoundation

/// Runs the camera and measures about 5 frames a second, or none while idle. A frame only outlives
/// its measurement as a cropped photo, and only when asked for.
nonisolated final class CameraFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Frame: Sendable {
        /// Nil when no face was found.
        var reading: FaceReading?
        var analysisTime: Duration
        var photo: Data?
    }

    enum Mode { case idle, measure, measureWithPhotos }

    static let frameGap = 0.2

    // Session setup and frame handling only touch their state on `queue`.
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "com.ethan.postureapp.camera")
    private let analyzer = FaceAnalyzer()
    private let photos = PhotoMaker()
    private var mode: Mode
    private var lastFrame = -Double.infinity
    private let onFrame: @Sendable (Frame) -> Void

    init(mode: Mode = .measure, onFrame: @escaping @Sendable (Frame) -> Void) {
        self.mode = mode
        self.onFrame = onFrame
    }

    func setMode(_ mode: Mode) { queue.async { [self] in self.mode = mode } }

    /// Calls back with whether the camera started.
    func start(cameraID: String, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard let device = AVCaptureDevice(uniqueID: cameraID),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input), session.canAddOutput(output)
            else {
                session.commitConfiguration()
                completion(false)
                return
            }
            session.addInput(input)
            session.addOutput(output)
            // A slightly open mouth is only a few pixels tall, so VGA would be too coarse.
            for preset in [AVCaptureSession.Preset.hd1280x720, .high] where session.canSetSessionPreset(preset) {
                session.sessionPreset = preset
                break
            }
            session.commitConfiguration()
            lastFrame = -.infinity
            session.startRunning()
            completion(session.isRunning)
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        let time = sampleBuffer.presentationTimeStamp.seconds
        guard mode != .idle, time - lastFrame >= Self.frameGap, let image = sampleBuffer.imageBuffer else { return }
        lastFrame = time
        let clock = ContinuousClock()
        let start = clock.now
        let reading = analyzer.read(image)
        let analysisTime = clock.now - start
        let photo = mode == .measureWithPhotos ? reading.flatMap { photos.jpeg(image, around: $0.face) } : nil
        onFrame(Frame(reading: reading, analysisTime: analysisTime, photo: photo))
    }
}

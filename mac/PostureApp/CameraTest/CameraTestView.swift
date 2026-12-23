import AVFoundation
import SwiftUI

struct CameraTestView: View {
    static let windowID = "camera-test"
    let model: CameraTestModel

    var body: some View {
        CameraTestContent(model: model)
            .onAppear { model.open() }
            .onDisappear { model.close() }
            // SwiftUI can keep a closed window's view alive, and the camera must not stay on.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if isThisWindow(note) { model.close() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if isThisWindow(note) { model.open() }
            }
    }

    private func isThisWindow(_ note: Notification) -> Bool {
        (note.object as? NSWindow)?.identifier?.rawValue.hasPrefix(Self.windowID) == true
    }
}

/// Everything in the window. It never starts the camera itself.
struct CameraTestContent: View {
    let model: CameraTestModel

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                preview
                LiveNumbers(burst: model.burst, milliseconds: model.analysisMilliseconds)
            }
            .frame(width: 440)
            VStack(alignment: .leading, spacing: 20) {
                recorder
                ResultsTable(title: "Posture", first: "Tall", second: "Slouched", rows: model.postureResults)
                ResultsTable(title: "Lip gap", first: "Closed", second: "Open", rows: [model.lipGapResult])
                ResultsTable(title: "Lip movement", first: "Open", second: "Talking", rows: [model.lipMovementResult])
                Text("Nothing here sends nudges. Only numbers are saved, never pictures.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 420)
        }
        .padding(24)
        .fixedSize()
    }

    private var preview: some View {
        ZStack {
            Color.black
            if model.state == .running {
                CameraPreview(session: model.feed.session)
                if let reading = model.reading { ReadingOverlay(reading: reading) }
            }
            if let message {
                VStack(spacing: 12) {
                    Text(message).multilineTextAlignment(.center)
                    if model.state == .noPermission {
                        Button("Open Camera settings") {
                            let link = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
                            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                .foregroundStyle(.white)
                .padding()
            }
        }
        .aspectRatio(model.reading?.frameAspect ?? 16 / 9, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 10))
    }

    private var message: String? {
        switch model.state {
        case .off, .starting: "Starting the camera…"
        case .noCamera: "No camera found. Open the lid or plug in a webcam."
        case .noPermission: "Posture App needs the camera for this test."
        case .failed: "The camera couldn’t start. Close other apps using it, then reopen this window."
        case .running: nil
        }
    }

    private var recorder: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Record each pose at least 3 times").font(.headline)
            Text(status).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading) {
                ForEach(Pose.allCases) { pose in
                    Button { model.record(pose) } label: {
                        Text("\(pose.title) (\(model.count(pose)))").frame(maxWidth: .infinity)
                    }
                }
                Button("Undo last") { model.undoLast() }.disabled(model.currentSamples.isEmpty)
            }
            .disabled(model.state != .running || isRecording)
        }
    }

    private var isRecording: Bool {
        switch model.recording {
        case .countdown, .measuring: true
        case .missed, nil: false
        }
    }

    private var status: String {
        switch model.recording {
        case .countdown(let pose, let seconds): "\(pose.title): get ready, \(seconds)…"
        case .measuring(let pose): "\(pose.title): hold it until the sound"
        case .missed: "Couldn’t see your face for long enough. Try again."
        case nil: "Click one, take the pose, and hold it until the sound."
        }
    }
}

private struct LiveNumbers: View {
    let burst: Burst?
    let milliseconds: Double?

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
            row("Face size", burst?.faceHeight, "share of the picture’s height")
            row("Face position", burst?.facePosition, "0 is the bottom, 1 is the top")
            row("Chin to shoulders", burst?.chinToShoulders, "in face heights")
            row("Head tilt", burst?.headTilt, "degrees", digits: 1)
            row("Lip gap", burst?.mouthGap, "share of face height")
            row("Lip movement", burst?.mouthMovement, "how much the gap changes")
            row("Work per frame", milliseconds, "milliseconds", digits: 0)
        }
    }

    private func row(_ title: String, _ value: Double?, _ unit: String, digits: Int = 3) -> some View {
        GridRow {
            Text(title)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(digits))) } ?? "–")
                .monospacedDigit().fontWeight(.semibold)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

private struct ResultsTable: View {
    let title: String
    let first: String
    let second: String
    let rows: [Comparison]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                GridRow {
                    Text("")
                    Text(first)
                    Text(second)
                    Text("Tells them apart?")
                }
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.title)
                        Text(format(row.first)).monospacedDigit()
                        Text(format(row.second)).monospacedDigit()
                        Text(label(row.verdict)).foregroundStyle(color(row.verdict)).fontWeight(.medium)
                    }
                }
            }
        }
    }

    private func format(_ values: [Double]) -> String {
        Comparison.average(values).map { $0.formatted(.number.precision(.fractionLength(3))) } ?? "–"
    }

    private func label(_ verdict: Comparison.Verdict) -> String {
        switch verdict {
        case .needsMore: "Needs 3 of each"
        case .clear: "Yes, clearly"
        case .close: "Barely"
        case .overlapping: "No, they overlap"
        }
    }

    private func color(_ verdict: Comparison.Verdict) -> Color {
        switch verdict {
        case .needsMore: .secondary
        case .clear: .green
        case .close: .orange
        case .overlapping: .red
        }
    }
}

/// Marks what the app found, mirrored to match the preview.
private struct ReadingOverlay: View {
    let reading: FaceReading

    var body: some View {
        Canvas { context, size in
            func place(_ point: CGPoint) -> CGPoint {
                CGPoint(x: (1 - point.x) * size.width, y: (1 - point.y) * size.height)
            }
            var lips = Path()
            lips.addLines(reading.lips.map(place))
            lips.closeSubpath()
            context.stroke(lips, with: .color(.yellow), lineWidth: 1.5)
            if reading.shoulders.count == 2 {
                var line = Path()
                line.addLines(reading.shoulders.map(place))
                context.stroke(line, with: .color(.cyan), lineWidth: 2)
            }
            let chin = place(reading.chin)
            context.fill(Path(ellipseIn: CGRect(x: chin.x - 4, y: chin.y - 4, width: 8, height: 8)), with: .color(.green))
        }
        .accessibilityHidden(true)
    }
}

private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let preview: AVCaptureVideoPreviewLayer

        init(session: AVCaptureSession) {
            preview = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            preview.videoGravity = .resizeAspect
            layer?.addSublayer(preview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
            if let connection = preview.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
        }
    }
}

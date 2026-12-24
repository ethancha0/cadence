import AppKit
import SwiftUI
import Testing
@testable import PostureApp

private func reading(gap: Double = 0, height: Double = 0.4, shoulders: Double? = 0.5) -> FaceReading {
    FaceReading(
        faceHeight: height, facePosition: 0.5, chinToShoulders: shoulders, headTilt: 2, mouthGap: gap,
        face: .zero, chin: .zero, lips: [], shoulders: [], frameAspect: 16.0 / 9
    )
}

struct FaceMathTests {
    /// A mouth 100 wide with the given gap, its corners raised by `smile`, rotated by `degrees`.
    private func mouth(gap: Double, smile: Double = 0, degrees: Double = 0) -> [CGPoint] {
        let points = [
            CGPoint(x: 0, y: smile), CGPoint(x: 50, y: gap / 2), CGPoint(x: 100, y: smile), CGPoint(x: 50, y: -gap / 2),
        ]
        let turn = CGAffineTransform(rotationAngle: degrees * .pi / 180)
        return points.map { $0.applying(turn) }
    }

    @Test func measuresTheGapAtTheMiddle() {
        #expect(FaceMath.lipGap(mouth(gap: 0)) == 0)
        #expect(abs(FaceMath.lipGap(mouth(gap: 8)) - 8) < 0.001)
    }

    @Test func smilingAndTiltingDoNotChangeTheGap() {
        #expect(abs(FaceMath.lipGap(mouth(gap: 0, smile: 15))) < 0.001)
        #expect(abs(FaceMath.lipGap(mouth(gap: 8, degrees: 20)) - 8) < 0.001)
    }

    @Test func noLipsMeansNoGap() { #expect(FaceMath.lipGap([]) == 0) }
}

struct BurstTests {
    @Test func needsMostOfTheFrames() {
        #expect(Burst(Array(repeating: reading(), count: 6)) == nil)
        #expect(Burst(Array(repeating: reading(), count: 7)) != nil)
    }

    @Test func oneBadFrameDoesNotMoveTheNumbers() throws {
        let burst = try #require(Burst(Array(repeating: reading(), count: 9) + [reading(height: 0.9)]))
        #expect(burst.faceHeight == 0.4)
    }

    @Test func talkingMovesAndAnOpenMouthDoesNot() throws {
        let open = try #require(Burst(Array(repeating: reading(gap: 0.05), count: 10)))
        let talking = try #require(Burst((0..<10).map { reading(gap: $0.isMultiple(of: 2) ? 0.01 : 0.09) }))
        #expect(open.mouthMovement < 0.001)
        #expect(talking.mouthMovement > 0.03)
    }

    @Test func shouldersOutOfViewMostOfTheTimeAreLeftOut() throws {
        let hidden = Array(repeating: reading(shoulders: nil), count: 6), seen = Array(repeating: reading(), count: 4)
        #expect(try #require(Burst(hidden + seen)).chinToShoulders == nil)
    }
}

struct ComparisonTests {
    private func verdict(_ first: [Double], _ second: [Double]) -> Comparison.Verdict {
        Comparison(title: "", first: first, second: second).verdict
    }

    @Test func judgesHowFarApartTwoPosesAre() {
        #expect(verdict([1, 2], [5, 6, 7]) == .needsMore)
        #expect(verdict([1, 1.5, 2], [5, 6, 7]) == .clear)
        #expect(verdict([5, 6, 7], [1, 1.5, 2]) == .clear)
        #expect(verdict([1, 3, 4], [5, 6, 7]) == .close)
        #expect(verdict([1, 3, 6], [5, 6, 7]) == .overlapping)
    }
}

@MainActor struct CameraSampleTests {
    private struct Away: PresenceSource {
        func read(now: Date) -> PresenceReading { .init(isAvailable: true, lastInput: now, isWatching: false) }
    }
    private struct OneCamera: CameraSource {
        var camera: CameraInfo?
        func usableCamera() -> CameraInfo? { camera }
    }

    @Test func samplesAreSavedAndReloaded() throws {
        let store = try LogStore(folder: nil)
        let burst = try #require(Burst(Array(repeating: reading(gap: 0.05), count: 10)))
        let sample = CameraSample(pose: .mouthOpen, camera: "FaceTime HD", burst: burst, takenAt: .now)
        store.add(sample)
        let model = CameraTestModel(cameras: OneCamera(), presence: Away(), store: store)
        #expect(model.samples.map(\.pose) == ["mouthOpen"])
        // Another camera's numbers are never mixed in.
        #expect(model.currentSamples.isEmpty)
        store.remove(sample)
        #expect(store.cameraSamples().isEmpty)
    }

    /// Draws the window offscreen with made-up samples. The camera stays off.
    @Test func rendersToAnImage() throws {
        let store = try LogStore(folder: nil)
        let camera = CameraInfo(name: "FaceTime HD", connection: .builtIn, isPhone: false)
        for i in 0..<3 {
            let step = Double(i) * 0.004
            for (pose, height, gap) in [(Pose.tall, 0.30, 0.0), (.slouched, 0.38, 0.0), (.mouthClosed, 0.3, 0.01), (.mouthOpen, 0.3, 0.012)] {
                let frames = Array(repeating: reading(gap: gap + step, height: height + step), count: 10)
                store.add(CameraSample(pose: pose, camera: camera.name, burst: try #require(Burst(frames)), takenAt: .now))
            }
        }
        let model = CameraTestModel(cameras: OneCamera(), presence: Away(), store: store)
        model.preview(camera: camera)
        let host = NSHostingView(rootView: CameraTestContent(model: model).background(.white).environment(\.colorScheme, .light))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appending(path: "camera-test.png"))
        #expect(model.postureResults[0].verdict == .clear)
        #expect(model.lipGapResult.verdict == .overlapping)
        #expect(model.lipMovementResult.verdict == .needsMore)
    }
}

import AppKit
import CoreVideo
import SwiftData
import Testing
@testable import PostureApp

/// Ten frames with the same gap, or one that swings by `movement` either way.
nonisolated func mouthBurst(gap: Double, movement: Double = 0) -> Burst? {
    Burst((0..<10).map { i in
        FaceReading(
            faceHeight: 0.35, facePosition: 0.5, mouthGap: gap + (i.isMultiple(of: 2) ? movement : -movement),
            face: .zero, chin: .zero, lips: [], shoulders: [], frameAspect: 16.0 / 9
        )
    })
}

/// A 1280 by 720 frame, red on the left and blue on the right.
nonisolated func twoColorFrame() throws -> CVPixelBuffer {
    var created: CVPixelBuffer?
    CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_32BGRA, nil, &created)
    let buffer = try #require(created)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
    for y in 0..<720 { for x in 0..<1280 { base[y * stride + x] = x < 640 ? 0xFFFF_0000 : 0xFF00_00FF } }
    return buffer
}

struct MouthCheckTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    /// Runs 5-second ticks and returns when each look and flag happened.
    private func run(minutes: Double, _ burst: (TimeInterval) -> Burst?) -> (looks: [TimeInterval], flags: [TimeInterval]) {
        var check = MouthCheck(), looks: [TimeInterval] = [], flags: [TimeInterval] = []
        for time in stride(from: 0.0, through: minutes * 60, by: 5) {
            guard let look = check.lookDue(now: t0 + time) else { continue }
            looks.append(time)
            if check.finished(look, burst: burst(time)) { flags.append(time) }
        }
        return (looks, flags)
    }

    @Test func looksEvery30Seconds() {
        #expect(run(minutes: 2) { _ in mouthBurst(gap: 0) }.looks == [30, 60, 90, 120])
    }

    @Test func flagsOnlyWhenTheSecondLookAgrees() {
        #expect(run(minutes: 0.7) { _ in mouthBurst(gap: 0.03) }.flags == [40])
        let yawn = run(minutes: 2) { mouthBurst(gap: $0 == 30 ? 0.03 : 0) }
        #expect(yawn.flags.isEmpty)
        #expect(yawn.looks == [30, 40, 70, 100])
    }

    @Test func talkingAndNoFaceAreIgnored() {
        #expect(run(minutes: 5) { _ in mouthBurst(gap: 0.055, movement: 0.02) }.flags.isEmpty)
        #expect(run(minutes: 5) { _ in nil }.flags.isEmpty)
    }

    /// The gap and movement of every pose Ethan recorded on 2026-12-23.
    @Test func agreesWithTheRecordedSamples() throws {
        let open = [(0.0300, 0.0040), (0.0276, 0.0053), (0.0295, 0.0065), (0.0327, 0.0047)]
        let notOpen = [
            (0.0046, 0.0020), (0.0024, 0.0012), (0.0022, 0.0016), (0.0024, 0.0019), (0.0014, 0.0015),
            (0.0012, 0.0020), (0.0040, 0.0028), (0.0066, 0.0025), (0.0049, 0.0030), (0.0034, 0.0032),
            (0.0020, 0.0026), (0.0015, 0.0016), (0.0022, 0.0022),
            (0.0647, 0.0272), (0.0503, 0.0214), (0.0571, 0.0166),
        ]
        for (gap, movement) in open {
            #expect(MouthCheck().isOpen(try #require(mouthBurst(gap: gap, movement: movement))))
        }
        for (gap, movement) in notOpen {
            var burst = try #require(mouthBurst(gap: gap))
            burst.mouthMovement = movement
            #expect(!MouthCheck().isOpen(burst))
        }
    }
}

struct MouthNudgeRuleTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)

    @Test func mouthNudgesStayQuietForTenMinutes() {
        var n = NudgeManager()
        n.mouthNudgeShown(now: t0)
        #expect(!n.allowsMouthNudge(now: t0 + 599))
        #expect(n.allowsMouthNudge(now: t0 + 600))
    }

    @Test func nudgesDoNotLandOnTopOfEachOther() {
        var n = NudgeManager()
        n.mouthNudgeShown(now: t0)
        #expect(!n.allowsWalkNudge(now: t0 + 14))
        #expect(n.allowsWalkNudge(now: t0 + 15))
        n.walkNudgeShown(now: t0 + 700)
        #expect(!n.allowsMouthNudge(now: t0 + 714))
        #expect(n.allowsMouthNudge(now: t0 + 715))
    }
}

struct PhotoTests {
    @Test func keepsToYourHeadAndShoulders() {
        let size = CGSize(width: 1280, height: 720)
        let crop = PhotoMaker.crop(around: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3), in: size)
        #expect(crop.width == 518 && crop.height == 518)
        #expect(crop.midX == 640)
        #expect(crop.maxY > 0.7 * 720)
        // Near an edge it slides back into the frame instead of shrinking.
        for x in [0.0, 0.85] {
            let edge = PhotoMaker.crop(around: CGRect(x: x, y: 0.75, width: 0.15, height: 0.25), in: size)
            #expect(CGRect(origin: .zero, size: size).contains(edge))
            #expect(edge.width == edge.height)
        }
    }

    @Test func photosAreSmallAndMirrored() throws {
        let face = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3)
        let data = try #require(PhotoMaker().jpeg(try twoColorFrame(), around: face))
        let image = try #require(NSBitmapImageRep(data: data))
        #expect(image.pixelsWide <= 481 && image.pixelsHigh <= 481)
        let left = try #require(image.colorAt(x: 40, y: 200)), right = try #require(image.colorAt(x: 440, y: 200))
        #expect(left.blueComponent > 0.8 && left.redComponent < 0.2)
        #expect(right.redComponent > 0.8 && right.blueComponent < 0.2)
    }

    @Test func picksTheTypicalFrame() throws {
        let burst = try #require(mouthBurst(gap: 0.03))
        var frames = [0.01, 0.031, 0.06].enumerated().map { i, gap in
            CameraFeed.Frame(reading: reading(gap), analysisTime: .zero, photo: Data([UInt8(i)]))
        }
        frames.append(CameraFeed.Frame(reading: reading(0.03), analysisTime: .zero))
        #expect(CameraWatch.typicalPhoto(in: frames, of: burst) == Data([1]))
    }

    private func reading(_ gap: Double) -> FaceReading {
        FaceReading(
            faceHeight: 0.35, facePosition: 0.5, mouthGap: gap,
            face: .zero, chin: .zero, lips: [], shoulders: [], frameAspect: 16.0 / 9
        )
    }
}

@MainActor struct FlagStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "PostureAppTests-\(UUID().uuidString)")
    private func flag() -> Flag { Flag(at: .now, kind: "mouth", camera: "c", mouthGap: 0.03, mouthMovement: 0.004) }

    @Test func photosAreKeptFor30Days() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LogStore(folder: folder)
        store.add(flag(), photo: Data([1, 2, 3]))
        store.answer(try #require(store.flags().first), .fixed)
        let name = try #require(store.flags().first?.photo)
        let file = folder.appending(path: "Photos/\(name)")
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))

        store.deleteOldPhotos(now: .now + 29 * 86400)
        #expect(FileManager.default.fileExists(atPath: file.path))
        store.deleteOldPhotos(now: .now + 31 * 86400)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(store.flags().first?.photo == nil)
        #expect(store.flags().first?.response == "fixed")
    }

    /// Logs from before flags existed must still open.
    @Test func anOlderLogStillOpens() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let schema = Schema([WalkPrompt.self, DaySummary.self, CameraSample.self])
            let old = try ModelContainer(
                for: schema, configurations: ModelConfiguration(schema: schema, url: folder.appending(path: "log.store"))
            )
            old.mainContext.insert(WalkPrompt(shownAt: .now))
            try old.mainContext.save()
        }
        let store = try LogStore(folder: folder)
        #expect(store.prompts().count == 1)
        store.add(flag(), photo: nil)
        #expect(store.flags().count == 1)
    }
}

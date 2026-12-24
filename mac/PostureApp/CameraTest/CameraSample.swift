import Foundation
import SwiftData

/// One recorded pose from the camera test: numbers only, never a picture.
@Model
final class CameraSample {
    var takenAt: Date
    /// A `Pose`.
    var pose: String
    /// Numbers from different cameras can't be compared.
    var camera: String
    var faceHeight: Double
    var facePosition: Double
    var chinToShoulders: Double?
    var headTilt: Double?
    var mouthGap: Double
    var mouthMovement: Double

    init(pose: Pose, camera: String, burst: Burst, takenAt: Date) {
        self.takenAt = takenAt
        self.pose = pose.rawValue
        self.camera = camera
        faceHeight = burst.faceHeight
        facePosition = burst.facePosition
        chinToShoulders = burst.chinToShoulders
        headTilt = burst.headTilt
        mouthGap = burst.mouthGap
        mouthMovement = burst.mouthMovement
    }
}

nonisolated enum Pose: String, CaseIterable, Identifiable {
    case tall, slouched, mouthClosed, mouthOpen, talking
    var id: Self { self }

    var title: String {
        switch self {
        case .tall: "Sitting tall"
        case .slouched: "Slouched"
        case .mouthClosed: "Mouth closed"
        case .mouthOpen: "Slightly open"
        case .talking: "Talking"
        }
    }
}

/// Whether one number tells two poses apart.
nonisolated struct Comparison: Equatable, Identifiable {
    enum Verdict: Equatable {
        case needsMore
        /// Every sample falls on its own side, with room to spare.
        case clear
        /// They don't mix, but the space between them is small.
        case close
        case overlapping
    }

    static let samplesNeeded = 3

    var title: String
    var first: [Double]
    var second: [Double]
    var id: String { title }

    static func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    var verdict: Verdict {
        guard first.count >= Self.samplesNeeded, second.count >= Self.samplesNeeded,
              let low1 = first.min(), let high1 = first.max(), let low2 = second.min(), let high2 = second.max()
        else { return .needsMore }
        let space = max(low1 - high2, low2 - high1)
        guard space > 0 else { return .overlapping }
        return space >= max(high1 - low1, high2 - low2) ? .clear : .close
    }
}

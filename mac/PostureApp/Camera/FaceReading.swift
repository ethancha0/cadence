import CoreGraphics
import Foundation

/// What one camera frame says about your head and mouth. Points and sizes are fractions of the
/// frame, with the origin at the bottom left.
nonisolated struct FaceReading: Equatable, Sendable {
    /// Grows as your head comes forward.
    var faceHeight: Double
    /// Height of the middle of your face in the frame. Drops as you sink.
    var facePosition: Double
    /// Chin to shoulder line, in face heights. Nil when your shoulders are out of view.
    var chinToShoulders: Double?
    /// How far your head is tipped, in degrees.
    var headTilt: Double?
    /// Gap between the lips, as a fraction of face height, so distance doesn't matter.
    var mouthGap: Double

    var face: CGRect
    var chin: CGPoint
    var lips: [CGPoint]
    var shoulders: [CGPoint]
    /// Width divided by height.
    var frameAspect: Double
}

nonisolated enum FaceMath {
    /// The gap at the middle of the mouth. Measured across the line between its corners, so a
    /// tilted head or a smile doesn't read as an open mouth.
    static func lipGap(_ innerLips: [CGPoint]) -> Double {
        guard let left = innerLips.min(by: { $0.x < $1.x }), let right = innerLips.max(by: { $0.x < $1.x })
        else { return 0 }
        let width = hypot(right.x - left.x, right.y - left.y)
        guard width > 0 else { return 0 }
        let along = CGVector(dx: (right.x - left.x) / width, dy: (right.y - left.y) / width)
        let heights = innerLips.compactMap { point -> Double? in
            let x = point.x - left.x, y = point.y - left.y
            let position = (x * along.dx + y * along.dy) / width
            guard (0.3...0.7).contains(position) else { return nil }
            return y * along.dx - x * along.dy
        }
        guard let low = heights.min(), let high = heights.max() else { return 0 }
        return high - low
    }
}

/// About 2 seconds of readings, boiled down to one set of numbers.
nonisolated struct Burst: Equatable, Sendable {
    static let frameCount = 10

    var faceHeight: Double
    var facePosition: Double
    var chinToShoulders: Double?
    var headTilt: Double?
    var mouthGap: Double
    /// How much the gap moved during the burst. Talking and chewing move it, an open mouth doesn't.
    var mouthMovement: Double

    /// Nil until your face has been seen in most of a burst.
    init?(_ readings: [FaceReading]) {
        guard readings.count >= Self.frameCount * 7 / 10,
              let faceHeight = Self.median(readings.map(\.faceHeight)),
              let facePosition = Self.median(readings.map(\.facePosition)),
              let mouthGap = Self.median(readings.map(\.mouthGap))
        else { return nil }
        self.faceHeight = faceHeight
        self.facePosition = facePosition
        self.mouthGap = mouthGap
        let shoulders = readings.compactMap(\.chinToShoulders)
        chinToShoulders = shoulders.count * 2 > readings.count ? Self.median(shoulders) : nil
        headTilt = Self.median(readings.compactMap(\.headTilt))
        let mean = readings.map(\.mouthGap).reduce(0, +) / Double(readings.count)
        let variance = readings.map { ($0.mouthGap - mean) * ($0.mouthGap - mean) }.reduce(0, +)
        mouthMovement = (variance / Double(readings.count)).squareRoot()
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

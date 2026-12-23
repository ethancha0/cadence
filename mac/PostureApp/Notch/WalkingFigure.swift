import SwiftUI

/// A little person who walks while your session is counting, and stands still when it isn't.
struct WalkingFigure: View {
    var isWalking: Bool
    var height: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Two steps.
    private static let cycle: TimeInterval = 1.2
    /// It's on screen all day, so it only draws as often as it needs to.
    private static let framesPerSecond = 12.0

    var body: some View {
        let isMoving = isWalking && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / Self.framesPerSecond, paused: !isMoving)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let progress = time.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
            WalkerShape(progress: isMoving ? progress : isWalking ? 0.25 : nil)
        }
        .frame(width: height * 0.8, height: height)
        .accessibilityHidden(true)
    }
}

/// One moment of the walk, facing right.
nonisolated struct WalkerShape: Shape {
    /// 0 to 1 through two steps. Nil stands still.
    var progress: Double?

    func path(in rect: CGRect) -> Path {
        // Lengths are fractions of the height.
        let unit = rect.height, line = unit * 0.1
        func move(_ point: CGPoint, _ length: Double, _ degrees: Double) -> CGPoint {
            // Degrees forward from hanging straight down.
            let angle = degrees * .pi / 180
            return CGPoint(x: point.x + sin(angle) * length * unit, y: point.y + cos(angle) * length * unit)
        }
        func limb(from start: CGPoint, lengths: (Double, Double), angles: (Double, Double)) -> [CGPoint] {
            let joint = move(start, lengths.0, angles.0)
            return [start, joint, move(joint, lengths.1, angles.1)]
        }

        var legs = [(8.0, 8.0), (-8.0, -8.0)], arms = [(14.0, 14.0), (-14.0, -14.0)], lean = 0.0
        if let progress {
            let sides = [progress * 2 * .pi, progress * 2 * .pi + .pi]
            legs = sides.map { side in
                let thigh = 30 * sin(side)
                // The knee bends while the leg swings forward.
                return (thigh, thigh - 6 - 48 * max(0, cos(side)))
            }
            // Arms swing against the legs, with the elbows bent.
            arms = sides.map { (-32 * sin($0), -32 * sin($0) + 40) }
            lean = 6
        }

        let legLengths = (0.22, 0.22), armLengths = (0.16, 0.15)
        // Keep the lower foot on the ground, which also gives the walk its bounce.
        let reach = legs.map { move(move(.zero, legLengths.0, $0.0), legLengths.1, $0.1).y }.max() ?? 0
        let hip = CGPoint(x: rect.midX - unit * 0.02, y: rect.maxY - line / 2 - reach)
        let neck = move(hip, 0.24, 180 - lean), shoulder = move(hip, 0.22, 180 - lean)
        // Far enough up to leave a sliver of space above the neck.
        let head = move(neck, 0.17, 180 - lean), radius = unit * 0.09

        var lines = Path()
        lines.addLines([hip, neck])
        for leg in legs { lines.addLines(limb(from: hip, lengths: legLengths, angles: leg)) }
        for arm in arms { lines.addLines(limb(from: shoulder, lengths: armLengths, angles: arm)) }
        var figure = lines.strokedPath(StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        figure.addEllipse(in: CGRect(x: head.x - radius, y: head.y - radius, width: radius * 2, height: radius * 2))
        return figure
    }
}

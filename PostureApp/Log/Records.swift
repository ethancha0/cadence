import Foundation
import SwiftData

/// One walk prompt, from the first time it appears until you leave the Mac.
@Model
final class WalkPrompt {
    var shownAt: Date
    var snoozes = 0
    /// Walks cancelled before they counted.
    var stays = 0
    var endedAt: Date?
    /// A `WalkTimer.Outcome`. Nil while open, or if the app quit first.
    var outcome: String?

    init(shownAt: Date) { self.shownAt = shownAt }
}

/// One time the camera saw something worth a nudge.
@Model
final class Flag {
    enum Response: String { case fixed, wrongCall }

    var at: Date
    /// Only "mouth" for now.
    var kind: String
    var camera: String
    var mouthGap: Double
    var mouthMovement: Double
    /// File name in the photos folder. Nil without one, or once it's deleted.
    var photo: String?
    /// A `Response`. Nil when you didn't answer.
    var response: String?

    init(at: Date, kind: String, camera: String, mouthGap: Double, mouthMovement: Double) {
        self.at = at
        self.kind = kind
        self.camera = camera
        self.mouthGap = mouthGap
        self.mouthMovement = mouthMovement
    }
}

@Model
final class DaySummary {
    @Attribute(.unique) var day: Date
    var activeSeconds: TimeInterval = 0

    init(day: Date) { self.day = day }
}

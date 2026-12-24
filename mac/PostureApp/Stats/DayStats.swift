import Foundation

/// One day of the log, added up.
nonisolated struct DayStats: Equatable, Identifiable {
    var day: Date
    /// Nil when the app didn't run that day, which isn't the same as zero.
    var active: TimeInterval?
    /// Mouth nudges you didn't call wrong.
    var mouthNudges = 0
    var wrongCalls = 0
    /// Walks you chose and finished.
    var walks = 0
    /// Times you left after a nudge without choosing "walk".
    var steppedAway = 0
    var snoozes = 0
    var cancelledWalks = 0

    var id: Date { day }
    /// The same count as "breaks" in the menu.
    var breaks: Int { walks + steppedAway }
    var hours: Double { (active ?? 0) / 3600 }
}

nonisolated enum StatsText {
    static func time(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    static func count(_ number: Int, _ one: String, _ many: String) -> String { "\(number) \(number == 1 ? one : many)" }

    /// Averages only the days the app ran.
    static func averageActive(_ days: [DayStats]) -> TimeInterval {
        let active = days.compactMap(\.active)
        return active.isEmpty ? 0 : active.reduce(0, +) / Double(active.count)
    }
}

nonisolated enum StatsAxis {
    /// The top of an axis: an even number, so half of it is whole too.
    static func top(for highest: Double) -> Double {
        var scale = 1.0
        while true {
            for step in [2.0, 4, 6, 8, 10, 12, 16] where step * scale >= highest { return step * scale }
            scale *= 10
        }
    }
}

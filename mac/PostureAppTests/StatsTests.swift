import AppKit
import SwiftUI
import Testing
@testable import PostureApp

struct StatsRuleTests {
    @Test func axisTopsAreEvenAndHighEnough() {
        #expect([0, 1, 2, 3, 5, 9, 11, 13, 17, 95, 130].map(StatsAxis.top) == [2, 2, 2, 4, 6, 10, 12, 16, 20, 100, 160])
    }

    @Test func daysTheAppDidNotRunAreLeftOutOfTheAverage() {
        let days = [DayStats(day: .now, active: 3600), DayStats(day: .now), DayStats(day: .now, active: 7200)]
        #expect(StatsText.averageActive(days) == 5400)
        #expect(StatsText.averageActive([]) == 0)
        #expect(StatsText.time(5400) == "1 h 30 min")
    }
}

@MainActor struct StatsTests {
    private let today = Calendar.current.startOfDay(for: .now) + 12 * 3600
    private func ago(_ days: Int) -> Date { Calendar.current.date(byAdding: .day, value: -days, to: today) ?? today }

    @Test func addsUpEachDay() throws {
        let store = try LogStore(folder: nil)
        store.addActive(3600, at: ago(2))
        store.addActive(30, at: today)

        store.promptShown(at: ago(2))
        store.snoozed()
        store.snoozed()
        store.walkCancelled()
        store.promptEnded(.walked, at: ago(2))
        store.promptShown(at: ago(2))
        store.promptEnded(.steppedAway, at: ago(2))
        // Resetting by hand isn't a break.
        store.promptShown(at: today)
        store.promptEnded(.restarted, at: today)
        // Too long ago to show.
        store.promptShown(at: ago(7))
        store.promptEnded(.walked, at: ago(7))

        for response in [nil, Flag.Response.fixed, .wrongCall] {
            let flag = Flag(at: ago(2), kind: "mouth", camera: "", mouthGap: 0.03, mouthMovement: 0)
            store.add(flag, photo: nil)
            if let response { store.answer(flag, response) }
        }

        let days = store.stats(days: 7, endingOn: today)
        #expect(days.count == 7)
        #expect(days.map(\.day) == days.map(\.day).sorted())
        #expect(days[4] == DayStats(
            day: Calendar.current.startOfDay(for: ago(2)), active: 3600, mouthNudges: 2, wrongCalls: 1,
            walks: 1, steppedAway: 1, snoozes: 2, cancelledWalks: 1
        ))
        // Yesterday the app wasn't running. Today counts time that isn't saved yet.
        #expect(days[5].active == nil)
        #expect(days[6].active == 30)
        #expect(days[6].breaks == 0)
        #expect(days.map(\.breaks).reduce(0, +) == 2)
    }

    /// Draws the window offscreen with made-up days. A table only draws its headings without a real window.
    @Test(arguments: [7, 30], ["light", "dark", "table"]) func rendersToAnImage(count: Int, style: String) throws {
        let isDark = style == "dark"
        let days = (0..<count).map { i in
            let day = Calendar.current.startOfDay(for: ago(count - 1 - i))
            if i == 2 { return DayStats(day: day) }
            return DayStats(
                day: day, active: Double(2 + i * 7 % 6) * 3600 + 1500, mouthNudges: i * 5 % 9, wrongCalls: i % 3,
                walks: i * 3 % 5, steppedAway: i % 2, snoozes: i * 4 % 7, cancelledWalks: i % 2
            )
        }
        // One of each: the plain window, and one with a day pointed at.
        let content = StatsContent(
            days: days, range: .constant(count), showsTable: .constant(style == "table"), pointedDay: isDark ? days[count - 3].day : nil
        )
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: FileManager.default.temporaryDirectory.appending(path: "stats-\(count)-\(style).png"))
    }
}

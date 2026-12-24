import AppKit
import Charts
import SwiftUI

struct StatsView: View {
    static let windowID = "stats"
    /// Loads this many days, oldest first and ending today.
    let load: (Int) -> [DayStats]
    @State private var range = 7
    @State private var showsTable = false
    @State private var days: [DayStats] = []

    var body: some View {
        StatsContent(days: days, range: $range, showsTable: $showsTable)
            .task(id: range) {
                // Keeps up while the window is open.
                while !Task.isCancelled {
                    days = load(range)
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }
}

struct StatsContent: View {
    let days: [DayStats]
    @Binding var range: Int
    @Binding var showsTable: Bool
    /// Shared, so pointing at a day in one chart shows it in all of them.
    @State var pointedDay: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Picker("Days", selection: $range) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .fixedSize()
                Spacer()
                Picker("View", selection: $showsTable) {
                    Text("Charts").tag(false)
                    Text("Table").tag(true)
                }
                .fixedSize()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if showsTable { table } else { charts }
        }
        .padding(20)
        .frame(width: 760, height: 520, alignment: .top)
    }

    private func total(_ value: KeyPath<DayStats, Int>) -> Int { days.map { $0[keyPath: value] }.reduce(0, +) }

    private var charts: some View {
        Grid(horizontalSpacing: 16, verticalSpacing: 16) {
            GridRow {
                DayChart(
                    title: "Time at your Mac", headline: StatsText.time(StatsText.averageActive(days)),
                    caption: "a day on average", unit: "h", days: days, value: \.hours, pointedDay: $pointedDay
                ) { StatsText.time($0.active ?? 0) }
                DayChart(
                    title: "Walk breaks", headline: "\(total(\.breaks))",
                    caption: "\(StatsText.count(total(\.walks), "walk", "walks")), stepped away \(StatsText.count(total(\.steppedAway), "time", "times"))",
                    days: days, value: { Double($0.breaks) }, pointedDay: $pointedDay
                ) { "\(StatsText.count($0.walks, "walk", "walks")), stepped away \(StatsText.count($0.steppedAway, "time", "times"))" }
            }
            GridRow {
                DayChart(
                    title: "Open-mouth nudges", headline: "\(total(\.mouthNudges))",
                    caption: "not counting \(StatsText.count(total(\.wrongCalls), "wrong call", "wrong calls"))",
                    days: days, value: { Double($0.mouthNudges) }, pointedDay: $pointedDay
                ) { "\(StatsText.count($0.mouthNudges, "nudge", "nudges")), \(StatsText.count($0.wrongCalls, "wrong call", "wrong calls"))" }
                DayChart(
                    title: "Snoozes", headline: "\(total(\.snoozes))",
                    caption: "and \(StatsText.count(total(\.cancelledWalks), "walk", "walks")) cancelled",
                    days: days, value: { Double($0.snoozes) }, pointedDay: $pointedDay
                ) { "\(StatsText.count($0.snoozes, "snooze", "snoozes")), \(StatsText.count($0.cancelledWalks, "walk", "walks")) cancelled" }
            }
        }
    }

    private var table: some View {
        Table(days.reversed()) {
            TableColumn("Day") { Text($0.day.formatted(.dateTime.weekday().month().day())) }.width(90)
            TableColumn("At your Mac") { day in Text(day.active.map(StatsText.time) ?? "–") }.width(78)
            TableColumn("Walks") { Text("\($0.walks)") }.width(42)
            TableColumn("Stepped away") { Text("\($0.steppedAway)") }.width(80)
            TableColumn("Snoozes") { Text("\($0.snoozes)") }.width(52)
            TableColumn("Cancelled") { Text("\($0.cancelledWalks)") }.width(58)
            TableColumn("Mouth nudges") { Text("\($0.mouthNudges)") }.width(82)
            TableColumn("Wrong calls") { Text("\($0.wrongCalls)") }.width(70)
        }
        .monospacedDigit()
    }
}

/// One measure by day. Point at a day to read it.
private struct DayChart: View {
    let title: String
    let headline: String
    let caption: String
    var unit = ""
    let days: [DayStats]
    let value: (DayStats) -> Double
    @Binding var pointedDay: Date?
    let detail: (DayStats) -> String

    private static let blue = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.20, green: 0.55, blue: 0.93, alpha: 1)
            : NSColor(srgbRed: 0.145, green: 0.49, blue: 0.88, alpha: 1)
    })

    private var pointed: DayStats? { days.first { $0.day == pointedDay } }

    private var readout: String {
        guard let pointed else { return caption }
        let day = pointed.day.formatted(.dateTime.weekday().month().day())
        return "\(day): \(pointed.active == nil ? "the app wasn’t running" : detail(pointed))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            Text(headline).font(.title.weight(.semibold))
            Text(readout)
                .font(.caption)
                .foregroundStyle(pointed == nil ? .secondary : .primary)
            chart.padding(.top, 8)
        }
        .lineLimit(1)
        .padding(14)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 10))
    }

    private var chart: some View {
        let top = StatsAxis.top(for: days.map(value).max() ?? 0)
        return Chart(days) { day in
            BarMark(
                x: .value("Day", day.day, unit: .day), y: .value(title, value(day)),
                width: .fixed(days.count > 7 ? 7 : 24)
            )
            .foregroundStyle(Self.blue)
            .opacity(pointed == nil || pointedDay == day.day ? 1 : 0.4)
            .clipShape(.rect(topLeadingRadius: days.count > 7 ? 2 : 4, topTrailingRadius: days.count > 7 ? 2 : 4))
            .accessibilityLabel(day.day.formatted(.dateTime.weekday(.wide).month().day()))
            .accessibilityValue(day.active == nil ? "The app wasn’t running" : detail(day))
        }
        .chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, top / 2, top]) { mark in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let number = mark.as(Double.self) {
                        Text("\(Int(number))\(unit.isEmpty || number == 0 ? "" : " \(unit)")").monospacedDigit()
                    }
                }
            }
        }
        .chartXAxis {
            // At noon, where the bars are centered.
            AxisMarks(values: labelledDays.map { $0.addingTimeInterval(12 * 60 * 60) }) { _ in
                AxisValueLabel(
                    format: days.count > 7 ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.abbreviated),
                    anchor: .top, collisionResolution: .disabled
                )
            }
        }
        // Room for the last date, which is wider than its bar.
        .chartXScale(range: .plotDimension(startPadding: 0, endPadding: days.count > 7 ? 14 : 0))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(.rect).onContinuousHover { phase in
                    pointedDay = switch phase {
                    case .active(let point): day(at: point, proxy, geometry)
                    case .ended: nil
                    }
                }
            }
        }
    }

    /// Every day for a week. For a month, every seventh, counting back from today.
    private var labelledDays: [Date] {
        guard days.count > 7 else { return days.map(\.day) }
        return days.indices.reversed().filter { (days.count - 1 - $0).isMultiple(of: 7) }.map { days[$0].day }
    }

    private func day(at point: CGPoint, _ proxy: ChartProxy, _ geometry: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let plot = geometry[frame]
        guard plot.minX...plot.maxX ~= point.x,
              let date = proxy.value(atX: point.x - plot.minX, as: Date.self)
        else { return nil }
        return days.last { $0.day <= date }?.day
    }
}

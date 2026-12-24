import Foundation

/// Everything the app says about your schedule, in one place.
nonisolated enum ScheduleText {
    /// What the island shows. Nil leaves it as it is without Cadence.
    /// - Parameter style: for tests. Its locale and time zone decide how times read.
    static func island(_ state: AgendaFeed.State, now: Date, style: Date.FormatStyle = .init()) -> IslandContent.Schedule? {
        switch state {
        case .waiting: nil
        case .signedOut: .init(title: "Not signed in to Cadence", detail: "Sign in from the menu bar to see your calendar")
        case .unreachable: .init(title: "Can’t reach Cadence", detail: "Your calendar will be back when it answers")
        case .ready(let agenda): schedule(agenda, now: now, style: style)
        }
    }

    /// The line in the menu.
    static func menu(_ state: AgendaFeed.State, now: Date, style: Date.FormatStyle = .init()) -> String {
        switch state {
        case .waiting: "Cadence: checking your calendar"
        case .signedOut: "Cadence: not signed in"
        case .unreachable: "Cadence: can’t reach it"
        case .ready(let agenda):
            if let error = agenda.calendarError {
                "Calendar problem: \(error)"
            } else {
                switch agenda.focus(now: now) {
                case .current(let item): "Now: \(item.title), \(length(item.end.timeIntervalSince(now))) left"
                case .upcoming(let item): "Next: \(item.title) in \(length(item.start.timeIntervalSince(now)))"
                case .none: agenda.next(after: now).map { "Next: \($0.title) \(at($0.start, now: now, style: style))" } ?? "Nothing coming up"
                }
            }
        }
    }

    /// "22m", or "1h 42m" from 100 minutes up, where minutes alone get hard to read. Never zero while there's time left.
    static func length(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return minutes < 100 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }

    // MARK: Private

    private static func schedule(_ agenda: Agenda, now: Date, style: Date.FormatStyle) -> IslandContent.Schedule {
        let next = agenda.next(after: now)
        switch agenda.focus(now: now) {
        case .current(let item):
            let left = item.end.timeIntervalSince(now)
            // "1h 42m left" doesn't fit beside the notch.
            let pill = length(left)
            let after = next.map { " · Next: \($0.title) \(at($0.start, now: now, style: style))" } ?? ""
            return .init(
                pill: pill.contains("h") ? pill : "\(pill) left", title: item.title,
                detail: "Until \(clock(item.end, style))\(after)"
            )
        case .upcoming(let item):
            return .init(
                pill: "in \(length(item.start.timeIntervalSince(now)))", title: item.title,
                detail: "Starts \(at(item.start, now: now, style: style))"
            )
        case .none:
            // A calendar that didn't load may hold something, so don't promise free time.
            if agenda.calendarError != nil {
                let detail = next.map { "Next: \($0.title) \(at($0.start, now: now, style: style))" }
                return .init(title: "A calendar didn’t load", detail: detail ?? "Nothing else coming up")
            }
            guard let next else { return .init(title: "Nothing coming up", detail: "Free for the next 24 hours") }
            let title = isToday(next.start, now: now, style: style) ? "Free until \(clock(next.start, style))" : "Free for the rest of today"
            return .init(title: title, detail: "Next: \(next.title) \(at(next.start, now: now, style: style))")
        }
    }

    /// "at 2:00", or "tomorrow at 9:00".
    private static func at(_ date: Date, now: Date, style: Date.FormatStyle) -> String {
        "\(isToday(date, now: now, style: style) ? "" : "tomorrow ")at \(clock(date, style))"
    }

    /// "2:00", or "14:00" for people who use that.
    private static func clock(_ date: Date, _ style: Date.FormatStyle) -> String {
        // `.hour(.defaultDigits(amPM: .omitted))` writes "02:00", so take AM and PM out afterwards.
        let text = date.formatted(style.hour().minute().attributed)
        return text.runs.filter { $0.foundation.dateField != .amPM }
            .map { String(text[$0.range].characters) }.joined()
            .trimmingCharacters(in: .whitespaces)
    }

    private static func isToday(_ date: Date, now: Date, style: Date.FormatStyle) -> Bool {
        var calendar = style.calendar
        calendar.timeZone = style.timeZone
        return calendar.isDate(date, inSameDayAs: now)
    }
}

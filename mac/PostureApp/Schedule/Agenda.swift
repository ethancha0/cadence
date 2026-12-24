import Foundation

/// What's on your calendar from now to a day ahead, as Cadence sent it. Pure: it's told the time.
nonisolated struct Agenda: Equatable, Sendable {
    struct Item: Equatable, Identifiable, Sendable {
        var id: String
        var title: String
        var start: Date
        var end: Date
    }

    /// What the island is about.
    enum Focus: Equatable {
        case current(Item)
        case upcoming(Item)
        case none
    }

    /// How early something shows up beside the notch.
    static let upcomingWindow: TimeInterval = 10 * 60

    var items: [Item]
    /// Set when Cadence couldn't read a calendar, so something may be missing.
    var calendarError: String?

    /// If two things overlap, the one that started last.
    func focus(now: Date) -> Focus {
        if let current = items.filter({ $0.start <= now && now < $0.end }).max(by: { $0.start < $1.start }) {
            return .current(current)
        }
        if let next = next(after: now), next.start.timeIntervalSince(now) <= Self.upcomingWindow {
            return .upcoming(next)
        }
        return .none
    }

    func next(after now: Date) -> Item? {
        items.filter { $0.start > now }.min { $0.start < $1.start }
    }
}

nonisolated extension Agenda: Decodable {
    private enum CodingKeys: String, CodingKey {
        case items
        case calendarError = "calendar_error"
    }

    static func decode(_ data: Data) throws -> Agenda {
        let decoder = JSONDecoder()
        // `.iso8601` rejects fractions of a second, and JavaScript always writes them.
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a date: \(text)")
        }
        return try decoder.decode(Agenda.self, from: data)
    }

    static func parseDate(_ text: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

nonisolated extension Agenda.Item: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, title
        case start = "starts_at"
        case end = "ends_at"
    }
}

import Foundation

/// When to ask Cadence for the agenda, and how long to believe the last answer. Pure: it's told the time.
nonisolated struct AgendaFeed {
    enum State: Equatable {
        case signedOut
        /// Signed in, with no answer to go on yet.
        case waiting
        case ready(Agenda)
        case unreachable
    }

    static let interval: TimeInterval = 60
    /// An old answer still counts down by itself, but plans change.
    static let trustedFor: TimeInterval = 15 * 60

    private(set) var state = State.signedOut
    private var account: String?
    private var answeredAt: Date?
    private var lastAsked: Date?
    private var wasPresent = false
    /// The question being waited for. Answers to any other are ignored, such as one from before signing out.
    private var asking: Int?
    private var questions = 0

    /// Call on every tick. Returns a question to pass back with the answer, or nil if there's nothing to ask yet.
    /// - Parameter account: who's signed in, nil for nobody.
    mutating func ask(account: String?, isPresent: Bool, now: Date) -> Int? {
        defer { wasPresent = isPresent }
        // Nobody sees another account's calendar.
        if account != self.account { reset(to: account) }
        guard account != nil else { return nil }
        // Not `unreachable` yet: after a long absence nobody has asked.
        if case .ready = state, let answeredAt, now.timeIntervalSince(answeredAt) >= Self.trustedFor { state = .waiting }

        let isDue = lastAsked.map { now.timeIntervalSince($0) >= Self.interval } ?? true
        guard isPresent, asking == nil, isDue || !wasPresent else { return nil }
        lastAsked = now
        questions += 1
        asking = questions
        return questions
    }

    /// - Parameter agenda: nil when it couldn't be fetched. The last answer stays until it's too old.
    mutating func answer(_ question: Int, _ agenda: Agenda?, now: Date) {
        guard asking == question else { return }
        asking = nil
        if let agenda {
            state = .ready(agenda)
            answeredAt = now
        } else if state == .waiting {
            state = .unreachable
        }
    }

    private mutating func reset(to account: String?) {
        self.account = account
        state = account == nil ? .signedOut : .waiting
        answeredAt = nil
        lastAsked = nil
        asking = nil
    }
}

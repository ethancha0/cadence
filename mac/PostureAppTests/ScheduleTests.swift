import Foundation
import Testing
@testable import PostureApp

/// Wednesday, December 23, 2026 at 1:00 PM in Los Angeles.
private let now = Date(timeIntervalSince1970: 1_798_059_600)
private let style = Date.FormatStyle(
    locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "America/Los_Angeles")!
)

/// Starts and ends are minutes from now.
private func item(_ title: String, _ start: Double, _ end: Double) -> Agenda.Item {
    .init(id: title, title: title, start: now + start * 60, end: now + end * 60)
}

struct AgendaTests {
    @Test func readsWhatCadenceSends() throws {
        let json = """
        {"items":[
          {"id":"a","title":"LeetCode","starts_at":"2026-12-23T22:00:00.000Z","ends_at":"2026-12-23T22:30:00.250Z"},
          {"id":"b","title":"Dinner","starts_at":"2026-12-24T03:00:00Z","ends_at":"2026-12-23T21:00:00-08:00","new":1}
        ],"calendar_error":null}
        """
        let agenda = try Agenda.decode(Data(json.utf8))
        #expect(agenda.items.map(\.title) == ["LeetCode", "Dinner"])
        #expect(agenda.items[0].start == now + 60 * 60)
        #expect(abs(agenda.items[0].end.timeIntervalSince(now + 90 * 60 + 0.25)) < 0.001)
        #expect(agenda.items[1].end == now + 8 * 60 * 60)
        #expect(agenda.calendarError == nil)
        #expect(throws: (any Error).self) { try Agenda.decode(Data("<html>".utf8)) }
        #expect(throws: (any Error).self) {
            try Agenda.decode(Data(json.replacing("2026-12-24T03:00:00Z", with: "tonight").utf8))
        }
    }

    @Test func theLatestStartWinsWhenThingsOverlap() {
        let long = item("Work", -120, 120), short = item("Standup", -5, 10)
        #expect(Agenda(items: [long, short]).focus(now: now) == .current(short))
        #expect(Agenda(items: [short, long]).focus(now: now + 10 * 60) == .current(long))
    }

    @Test func aBlockEndsOnTheDotAndTheNextTakesOver() {
        let first = item("First", -30, 0), second = item("Second", 0, 30)
        #expect(Agenda(items: [first, second]).focus(now: now - 1) == .current(first))
        #expect(Agenda(items: [first, second]).focus(now: now) == .current(second))
    }

    @Test func comingUpStartsTenMinutesBefore() {
        let agenda = Agenda(items: [item("Later", 60, 90), item("Soon", 11, 30)])
        #expect(agenda.focus(now: now) == .none)
        #expect(agenda.next(after: now)?.title == "Soon")
        #expect(agenda.focus(now: now + 60) == .upcoming(item("Soon", 11, 30)))
    }
}

struct ScheduleTextTests {
    private func island(_ items: Agenda.Item..., error: String? = nil) -> IslandContent.Schedule? {
        ScheduleText.island(.ready(Agenda(items: items, calendarError: error)), now: now, style: style)
    }

    @Test func saysWhatIsOnAndWhatIsNext() {
        #expect(island(item("LeetCode", -8, 22), item("Dinner", 360, 420)) == .init(
            pill: "22m left", title: "LeetCode", detail: "Until 1:22 · Next: Dinner at 7:00"
        ))
        #expect(island(item("Work", -8, 101.5)) == .init(pill: "1h 42m", title: "Work", detail: "Until 2:41"))
        #expect(island(item("LeetCode", 7.5, 60)) == .init(
            pill: "in 8m", title: "LeetCode", detail: "Starts at 1:07"
        ))
    }

    @Test func saysWhenYouAreFree() {
        #expect(island(item("LeetCode", 60, 90)) == .init(title: "Free until 2:00", detail: "Next: LeetCode at 2:00"))
        #expect(island(item("Class", 20 * 60, 21 * 60)) == .init(
            title: "Free for the rest of today", detail: "Next: Class tomorrow at 9:00"
        ))
        #expect(island() == .init(title: "Nothing coming up", detail: "Free for the next 24 hours"))
    }

    @Test func doesNotCallItFreeTimeWhenACalendarIsMissing() {
        #expect(island(item("LeetCode", 60, 90), error: "Google timed out") == .init(
            title: "A calendar didn’t load", detail: "Next: LeetCode at 2:00"
        ))
        #expect(ScheduleText.menu(.ready(Agenda(items: [], calendarError: "Google timed out")), now: now)
            == "Calendar problem: Google timed out")
    }

    @Test func theMenuSaysTheSame() {
        let agenda = Agenda(items: [item("LeetCode", -8, 22)])
        #expect(ScheduleText.menu(.ready(agenda), now: now, style: style) == "Now: LeetCode, 22m left")
        #expect(ScheduleText.menu(.unreachable, now: now) == "Cadence: can’t reach it")
        #expect(ScheduleText.island(.waiting, now: now) == nil)
    }

    @Test func keepsA24HourClock() {
        let german = Date.FormatStyle(locale: Locale(identifier: "de_DE"), timeZone: style.timeZone)
        let state = AgendaFeed.State.ready(Agenda(items: [item("LeetCode", 60, 90)]))
        #expect(ScheduleText.island(state, now: now, style: german)?.title == "Free until 14:00")
    }

    @Test func neverRoundsDownToNothing() {
        #expect(ScheduleText.length(1) == "1m")
        #expect(ScheduleText.length(99 * 60) == "99m")
        #expect(ScheduleText.length(100 * 60) == "1h 40m")
    }
}

struct AgendaFeedTests {
    private let agenda = Agenda(items: [])

    @Test func anOldAnswerIsDroppedAndTheNextFailureSaysSo() throws {
        var feed = AgendaFeed()
        let firstQuestion = feed.ask(account: "a", isPresent: true, now: now)
        let first = try #require(firstQuestion)
        #expect(feed.state == .waiting)
        feed.answer(first, agenda, now: now)
        #expect(feed.state == .ready(agenda))
        let secondQuestion = feed.ask(account: "a", isPresent: true, now: now + 60)
        let second = try #require(secondQuestion)
        feed.answer(second, nil, now: now + 60)
        #expect(feed.state == .ready(agenda))
        let thirdQuestion = feed.ask(account: "a", isPresent: true, now: now + 15 * 60)
        let third = try #require(thirdQuestion)
        #expect(feed.state == .waiting)
        feed.answer(third, nil, now: now + 15 * 60)
        #expect(feed.state == .unreachable)
    }

    @Test func anotherAccountNeverSeesTheOldOne() throws {
        var feed = AgendaFeed()
        let firstQuestion = feed.ask(account: "a", isPresent: true, now: now)
        let first = try #require(firstQuestion)
        let secondQuestion = feed.ask(account: "b", isPresent: true, now: now + 5)
        let second = try #require(secondQuestion)
        feed.answer(first, agenda, now: now + 6)
        #expect(feed.state == .waiting)
        feed.answer(second, agenda, now: now + 7)
        #expect(feed.state == .ready(agenda))
        #expect(feed.ask(account: nil, isPresent: true, now: now + 10) == nil)
        #expect(feed.state == .signedOut)
    }
}

/// Stands in for Cadence and its sign-in service.
@MainActor private final class FakeWeb: WebSending {
    var requests: [URLRequest] = []
    var passwordAnswer = (200, "")
    var refreshAnswer = (200, "")
    /// The access tokens Cadence accepts.
    var accepted: Set<String> = []
    var isOffline = false
    var signInURL = "https://auth.example.com"

    static func tokens(_ n: Int, expiresIn: Int = 3600) -> String {
        #"{"access_token":"access\#(n)","refresh_token":"refresh\#(n)","expires_in":\#(expiresIn),"user":{"email":"me@example.com"}}"#
    }

    func count(_ part: String) -> Int { requests.count { $0.url!.absoluteString.contains(part) } }

    @MainActor func send(_ request: URLRequest) async throws -> (Data, Int) {
        requests.append(request)
        // Lets another request overtake this one, as on a real network.
        await Task.yield()
        if isOffline { throw URLError(.notConnectedToInternet) }
        let url = request.url!.absoluteString
        let (status, body): (Int, String)
        if url.contains("grant_type=password") {
            (status, body) = passwordAnswer
        } else if url.contains("grant_type=refresh_token") {
            (status, body) = refreshAnswer
        } else if url.contains("logout") {
            (status, body) = (204, "")
        } else if let token = request.value(forHTTPHeaderField: "Authorization")?.dropFirst(7), accepted.contains(String(token)) {
            (status, body) = (200, #"{"items":[],"calendar_error":null}"#)
        } else {
            (status, body) = (401, #"{"error":"Signed out","auth":{"url":"\#(signInURL)","key":"public"}}"#)
        }
        return (Data(body.utf8), status)
    }
}

@MainActor struct CadenceAccountTests {
    private let web = FakeWeb()
    private let vault = MemoryVault()

    private func signedIn(expiresIn: TimeInterval) -> CadenceAccount {
        vault.session = CadenceSession(
            email: "me@example.com", place: .init(url: URL(string: "https://auth.example.com")!, key: "public"),
            accessToken: "access1", refreshToken: "refresh1", expiresAt: .now + expiresIn
        )
        return CadenceAccount(web: web, vault: vault)
    }

    @Test func signingInKeepsTheTokensAndNotThePassword() async throws {
        web.passwordAnswer = (200, FakeWeb.tokens(1))
        web.accepted = ["access1"]
        let account = CadenceAccount(web: web, vault: vault)
        #expect(account.email == nil)
        try await account.signIn(email: "me@example.com", password: "hunter2")
        #expect(account.email == "me@example.com")
        #expect(vault.session?.refreshToken == "refresh1")
        let request = try #require(web.requests.last)
        #expect(request.url?.absoluteString == "https://auth.example.com/auth/v1/token?grant_type=password")
        #expect(request.value(forHTTPHeaderField: "apikey") == "public")
        let session = try #require(vault.session)
        let kept = try JSONEncoder().encode(session)
        #expect(!String(decoding: kept, as: UTF8.self).contains("hunter2"))
        #expect(await account.agenda() == Agenda(items: []))
        // Quit and reopened.
        #expect(CadenceAccount(web: web, vault: vault).email == "me@example.com")
    }

    @Test func signInProblemsAreExplained() async {
        let account = CadenceAccount(web: web, vault: vault)
        web.passwordAnswer = (400, #"{"code":400,"error_code":"invalid_credentials","msg":"Invalid login credentials"}"#)
        await #expect(throws: CadenceAccount.Problem.wrongPassword) { try await account.signIn(email: "a", password: "b") }
        web.passwordAnswer = (400, #"{"code":400,"error_code":"email_not_confirmed","msg":"Email not confirmed"}"#)
        await #expect(throws: CadenceAccount.Problem.refused("Email not confirmed")) { try await account.signIn(email: "a", password: "b") }
        web.isOffline = true
        await #expect(throws: CadenceAccount.Problem.unreachable) { try await account.signIn(email: "a", password: "b") }
        #expect(vault.session == nil)
    }

    @Test func thePasswordIsNeverSentUnencrypted() async {
        web.signInURL = "http://auth.example.com"
        let account = CadenceAccount(web: web, vault: vault)
        await #expect(throws: CadenceAccount.Problem.self) { try await account.signIn(email: "a", password: "b") }
        #expect(web.count("grant_type=password") == 0)
    }

    @Test func anExpiredTokenIsRenewedOnceForEveryoneWaiting() async {
        let account = signedIn(expiresIn: 10)
        web.refreshAnswer = (200, FakeWeb.tokens(2))
        web.accepted = ["access2"]
        async let one = account.agenda()
        async let two = account.agenda()
        let answers = await [one, two]
        #expect(answers.allSatisfy { $0 != nil })
        #expect(web.count("grant_type=refresh_token") == 1)
        #expect(vault.session?.refreshToken == "refresh2")
    }

    @Test func aRefusedTokenIsRenewedAndTriedAgain() async {
        let account = signedIn(expiresIn: 3600)
        web.refreshAnswer = (200, FakeWeb.tokens(2))
        web.accepted = ["access2"]
        #expect(await account.agenda() != nil)
        #expect(web.count("api/agenda") == 2)
    }

    @Test func onlyAClearNoSignsYouOut() async {
        let account = signedIn(expiresIn: 10)
        web.isOffline = true
        #expect(await account.agenda() == nil)
        web.isOffline = false
        web.refreshAnswer = (503, "busy")
        #expect(await account.agenda() == nil)
        #expect(account.email == "me@example.com")
        web.refreshAnswer = (400, #"{"code":400,"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token"}"#)
        #expect(await account.agenda() == nil)
        #expect(account.email == nil)
        #expect(vault.session == nil)
    }

    @Test func signingOutDuringARenewalStaysSignedOut() async {
        let account = signedIn(expiresIn: 10)
        web.refreshAnswer = (200, FakeWeb.tokens(2))
        async let answer = account.agenda()
        while web.count("grant_type=refresh_token") == 0 { await Task.yield() }
        account.signOut()
        #expect(await answer == nil)
        #expect(account.email == nil)
        #expect(vault.session == nil)
    }

    @Test func onlyHTTPSServersAreUsed() throws {
        let defaults = try #require(UserDefaults(suiteName: "PostureAppServerTests"))
        defer { defaults.removePersistentDomain(forName: "PostureAppServerTests") }
        #expect(CadenceAccount.server(from: defaults) == CadenceAccount.defaultServer)
        defaults.set("https://preview.example.com", forKey: CadenceAccount.serverKey)
        #expect(CadenceAccount.server(from: defaults).host() == "preview.example.com")
        defaults.set("http://example.com", forKey: CadenceAccount.serverKey)
        #expect(CadenceAccount.server(from: defaults) == CadenceAccount.defaultServer)
    }
}

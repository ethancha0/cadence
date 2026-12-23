import Foundation
import Observation
import os

/// Where the agenda comes from. A fake in tests.
protocol AgendaSource: AnyObject {
    /// Who's signed in, nil for nobody.
    var email: String? { get }
    /// Always calls back. Nil if it couldn't be fetched.
    func fetch(completion: @escaping (Agenda?) -> Void)
}

/// Your Cadence sign-in, and the only part of the app that talks to a server. It asks for the agenda
/// and sends nothing but the sign-in: no camera, mouth, posture or presence data.
@Observable
final class CadenceAccount: AgendaSource {
    enum Problem: Error, Equatable {
        case wrongPassword
        case unreachable
        case refused(String)

        var message: String {
            switch self {
            case .wrongPassword: "That email and password don’t match."
            case .unreachable: "Can’t reach Cadence. Check your connection and try again."
            case .refused(let reason): reason
            }
        }
    }

    /// `defaults write com.ethan.postureapp cadenceURL https://…` points a build at another deployment.
    static let defaultServer = URL(string: "https://cadence-peach-rho-65.vercel.app")!
    static let serverKey = "cadenceURL"
    /// Renew the access token this long before it runs out.
    private static let renewBefore: TimeInterval = 60

    private(set) var email: String?
    var isSignedIn: Bool { email != nil }

    @ObservationIgnored private var session: CadenceSession? { didSet { email = session?.email } }
    /// Refresh tokens only work once, so two renewals at the same time would sign you out.
    @ObservationIgnored private var renewal: Task<CadenceSession, any Error>?
    private let server: URL
    private let web: any WebSending
    private let vault: any SessionVault

    init(server: URL = CadenceAccount.defaultServer, web: any WebSending, vault: any SessionVault) {
        self.server = server
        self.web = web
        self.vault = vault
        session = vault.load()
        email = session?.email
    }

    static func server(from defaults: UserDefaults) -> URL {
        guard let text = defaults.string(forKey: serverKey), let url = URL(string: text), url.scheme == "https" else {
            return defaultServer
        }
        return url
    }

    // MARK: Signing in and out

    /// The password goes to Cadence's sign-in service and isn't kept.
    func signIn(email: String, password: String) async throws(Problem) {
        let place = try await signInPlace()
        let (data, status) = try await send(tokenRequest(
            place, grant: "password", body: ["email": email, "password": password]
        ))
        guard status == 200, let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else {
            throw Self.problem(data, status)
        }
        keep(CadenceSession(email: answer.user?.email ?? email, place: place, answer: answer, now: .now))
        Log.cadence.info("signed in")
    }

    func signOut() {
        guard let old = session else { return }
        renewal?.cancel()
        renewal = nil
        session = nil
        vault.delete()
        Log.cadence.info("signed out")
        // Ends this sign-in only. The website stays signed in.
        var request = URLRequest(url: old.place.url.appending(path: "auth/v1/logout").appending(queryItems: [
            URLQueryItem(name: "scope", value: "local"),
        ]))
        request.httpMethod = "POST"
        request.setValue(old.place.key, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(old.accessToken)", forHTTPHeaderField: "Authorization")
        Task { [web, request] in _ = try? await web.send(request) }
    }

    // MARK: The agenda

    func fetch(completion: @escaping (Agenda?) -> Void) {
        Task { completion(await agenda()) }
    }

    func agenda() async -> Agenda? {
        do {
            let first = try await liveSession()
            var (data, status) = try await send(agendaRequest(first))
            if status == 401 {
                // The clocks may disagree about when the token ran out. Try once with a new one.
                let renewed = try await renew(replacing: first)
                (data, status) = try await send(agendaRequest(renewed))
            }
            guard status == 200 else {
                Log.cadence.error("agenda failed with \(status)")
                return nil
            }
            return try Agenda.decode(data)
        } catch {
            Log.cadence.error("agenda failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Private

    private struct SignedOut: Error {}

    private func liveSession(now: Date = .now) async throws -> CadenceSession {
        guard let session else { throw SignedOut() }
        guard session.expiresAt.timeIntervalSince(now) <= Self.renewBefore else { return session }
        return try await renew(replacing: session)
    }

    private func renew(replacing old: CadenceSession) async throws -> CadenceSession {
        guard let session else { throw SignedOut() }
        // Someone else already did.
        guard session.refreshToken == old.refreshToken else { return session }
        if let renewal { return try await renewal.value }
        let task = Task { try await requestRenewal(of: old) }
        renewal = task
        defer { if renewal == task { renewal = nil } }
        return try await task.value
    }

    private func requestRenewal(of old: CadenceSession) async throws -> CadenceSession {
        let (data, status) = try await send(tokenRequest(
            old.place, grant: "refresh_token", body: ["refresh_token": old.refreshToken]
        ))
        // You may have signed out, or in as someone else, while this was on its way.
        guard session?.refreshToken == old.refreshToken else { throw SignedOut() }
        if status == 200, let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) {
            let new = CadenceSession(email: old.email, place: old.place, answer: answer, now: .now)
            keep(new)
            return new
        }
        // Only a clear no from the sign-in service signs you out. Anything else may pass.
        if [400, 401, 403].contains(status), (try? JSONDecoder().decode(ErrorAnswer.self, from: data)) != nil {
            session = nil
            vault.delete()
            Log.cadence.error("the sign-in is no longer valid")
            throw SignedOut()
        }
        throw Problem.unreachable
    }

    private func keep(_ new: CadenceSession) {
        session = new
        vault.save(new)
    }

    /// Cadence says where to sign in when you aren't, so the app doesn't need its own copy.
    private func signInPlace() async throws(Problem) -> SignInPlace {
        struct Answer: Decodable { var auth: SignInPlace }
        let (data, status) = try await send(URLRequest(url: agendaURL))
        guard status == 401, let place = try? JSONDecoder().decode(Answer.self, from: data).auth, place.url.scheme == "https" else {
            Log.cadence.error("no sign-in details, status \(status)")
            throw .refused("This version of Cadence doesn’t support the Mac app yet.")
        }
        return place
    }

    private var agendaURL: URL { server.appending(path: "api/agenda") }

    private func agendaRequest(_ session: CadenceSession) -> URLRequest {
        var request = URLRequest(url: agendaURL)
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func tokenRequest(_ place: SignInPlace, grant: String, body: [String: String]) -> URLRequest {
        var request = URLRequest(url: place.url.appending(path: "auth/v1/token").appending(queryItems: [
            URLQueryItem(name: "grant_type", value: grant),
        ]))
        request.httpMethod = "POST"
        request.setValue(place.key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        return request
    }

    private func send(_ request: URLRequest) async throws(Problem) -> (Data, Int) {
        do { return try await web.send(request) } catch { throw .unreachable }
    }

    private static func problem(_ data: Data, _ status: Int) -> Problem {
        let answer = try? JSONDecoder().decode(ErrorAnswer.self, from: data)
        if answer?.code == "invalid_credentials" { return .wrongPassword }
        if status == 429 { return .refused("Too many tries. Wait a minute, then try again.") }
        if status >= 500 { return .unreachable }
        return .refused(answer?.message ?? "Cadence didn’t accept that sign-in.")
    }
}

/// What the sign-in service sends back.
private nonisolated struct TokenAnswer: Decodable {
    struct User: Decodable { var email: String? }
    var access_token: String
    var refresh_token: String
    var expires_in: Double
    var user: User?
}

private nonisolated struct ErrorAnswer: Decodable {
    var code: String?
    var message: String?

    private enum CodingKeys: String, CodingKey { case error_code, msg, message, error, error_description }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try? c.decode(String.self, forKey: .error_code)
        let texts: [CodingKeys] = [.msg, .message, .error_description, .error]
        message = texts.lazy.compactMap { try? c.decode(String.self, forKey: $0) }.first
        guard code != nil || message != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not an error answer"))
        }
    }
}

nonisolated struct SignInPlace: Codable, Equatable, Sendable {
    var url: URL
    /// The publishable key. It's public: the website sends it to every visitor.
    var key: String
}

/// What's kept so you stay signed in. Never the password.
nonisolated struct CadenceSession: Codable, Equatable, Sendable {
    var email: String
    var place: SignInPlace
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

private extension CadenceSession {
    nonisolated init(email: String, place: SignInPlace, answer: TokenAnswer, now: Date) {
        self.init(
            email: email, place: place, accessToken: answer.access_token, refreshToken: answer.refresh_token,
            expiresAt: now + answer.expires_in
        )
    }
}

import Foundation
import Security
import os

/// Sends a request. A fake in tests, which never use the network.
nonisolated protocol WebSending: Sendable {
    /// Returns the body and status, or throws if there was no answer.
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

nonisolated struct Web: WebSending {
    /// Nothing is written to disk, cookies and answers included.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await Self.session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response.statusCode)
    }
}

/// Keeps the sign-in between launches.
protocol SessionVault: AnyObject {
    func load() -> CadenceSession?
    func save(_ session: CadenceSession)
    func delete()
}

final class KeychainVault: SessionVault {
    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "com.ethan.postureapp.cadence",
        kSecAttrAccount: "session",
    ]

    func load() -> CadenceSession? {
        var query = Self.item
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess, let data = found as? Data else {
            if status != errSecItemNotFound { report("read", status) }
            return nil
        }
        return try? JSONDecoder().decode(CadenceSession.self, from: data)
    }

    func save(_ session: CadenceSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        var status = SecItemUpdate(Self.item as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = Self.item
            item[kSecValueData] = data
            item[kSecAttrLabel] = "Posture App: Cadence sign-in"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        // Still signed in until the app quits.
        if status != errSecSuccess { report("save", status) }
    }

    func delete() {
        let status = SecItemDelete(Self.item as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { report("delete", status) }
    }

    private func report(_ step: String, _ status: OSStatus) {
        Log.cadence.error("keychain \(step, privacy: .public) failed: \(status)")
    }
}

/// Forgets everything when the app quits. Tests use it, so they never touch the Keychain.
final class MemoryVault: SessionVault {
    var session: CadenceSession?
    init(_ session: CadenceSession? = nil) { self.session = session }
    func load() -> CadenceSession? { session }
    func save(_ session: CadenceSession) { self.session = session }
    func delete() { session = nil }
}

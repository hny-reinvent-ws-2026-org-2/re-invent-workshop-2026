import Foundation
import Observation
import Security

/// Generic-password items of one Keychain service, by account.
struct Keychain: Sendable {
    let service: String

    func read(account: String) -> Data? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    func write(_ data: Data, account: String) {
        delete(account: account)
        var item = base(account)
        item[kSecValueData as String] = data
        // Readable after the first unlock, so a launch in the background works; never copied to another device.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    func delete(account: String) {
        SecItemDelete(base(account) as CFDictionary)
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}

/// The demo gate's token (README.md, "The demo gate"), kept in the Keychain, one per server. Never the password.
///
/// `state` tells the root view what to show: the gate screen (`required`), the person picker and the rest (`open`), or
/// a short wait while the app asks the server whether it has a gate at all (`checking`: no token yet).
/// `token` is safe to read from any thread (the API client does).
@Observable
final class GateStore: @unchecked Sendable {
    enum State: Equatable {
        case checking
        case required(Reason)
        case open
    }

    /// Why the gate screen is shown (the `app.gate.reason` attribute).
    enum Reason: String {
        /// Nobody has signed in to the gate on this server yet.
        case noToken = "no_token"
        /// A call came back 401 `gate_required`: the token ran out, or the user or password changed.
        case expired = "gate_required"
    }

    private struct Entry: Codable {
        var token: String
        var expiresAt: Double
    }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let keychain: Keychain
    @ObservationIgnored private let lock = NSLock()
    @ObservationIgnored private var cachedServer: String?
    @ObservationIgnored private var cachedEntry: Entry?

    private(set) var state: State = .checking

    init(settings: AppSettings, keychain: Keychain = Keychain(service: "com.fakeco.securities.gate")) {
        self.settings = settings
        self.keychain = keychain
        state = token == nil ? .checking : .open
    }

    /// The token for the current server, unless it has run out.
    var token: String? {
        let server = settings.serverURL
        return lock.withLock {
            if cachedServer != server {
                cachedServer = server
                cachedEntry = keychain.read(account: server).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
            }
            guard let entry = cachedEntry, entry.expiresAt > Date().timeIntervalSince1970 else { return nil }
            return entry.token
        }
    }

    /// The server changed: use that server's token, or ask it whether it has a gate.
    @MainActor func serverChanged() {
        state = token == nil ? .checking : .open
    }

    /// Keeps the token the gate gave and lets the app in.
    @MainActor func signedIn(token: String, expiresAt: Double) {
        let server = settings.serverURL
        let entry = Entry(token: token, expiresAt: expiresAt)
        lock.withLock {
            cachedServer = server
            cachedEntry = entry
        }
        if let data = try? JSONEncoder().encode(entry) { keychain.write(data, account: server) }
        state = .open
    }

    /// The server answered the check without a token: a gate that asks (true), or none (false, the gate is off).
    @MainActor func checked(gateRequired: Bool) {
        guard state == .checking else { return }
        state = gateRequired ? .required(.noToken) : .open
    }

    /// A call came back 401 `gate_required`. `sentToken` is the token that call carried; a late answer to a call made
    /// with an older token does not drop a token the user has signed in with since. Returns whether the gate screen
    /// is now due.
    @MainActor @discardableResult
    func rejected(sentToken: String?) -> Bool {
        guard state == .open, token == sentToken else { return false }
        let server = settings.serverURL
        lock.withLock {
            cachedServer = server
            cachedEntry = nil
        }
        keychain.delete(account: server)
        state = .required(sentToken == nil ? .noToken : .expired)
        return true
    }
}

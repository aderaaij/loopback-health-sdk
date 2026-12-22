import Foundation
#if canImport(Security)
import Security
#endif

/// Everything needed to be signed in again after a restart. Kept as one, so a
/// token never ends up with another server's address.
public struct Credentials: Codable, Equatable, Sendable {
    public var server: URL
    public var fallback: URL?
    public var token: String
    /// To revoke the token when signing out. Nil for a token that was pasted.
    public var tokenId: UUID?
    public var account: Account
}

public protocol CredentialStore: Sendable {
    /// Nil when there are none. Throws when they can't be read now, as on a
    /// phone that has not been unlocked since it started.
    func load() throws -> Credentials?
    func save(_ credentials: Credentials) throws
    func delete() throws
}

/// Forgets everything when the app ends. For tests and previews.
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: Credentials?

    public init(_ credentials: Credentials? = nil) { self.credentials = credentials }
    public func load() -> Credentials? { lock.withLock { credentials } }
    public func save(_ credentials: Credentials) { lock.withLock { self.credentials = credentials } }
    public func delete() { lock.withLock { credentials = nil } }
}

#if canImport(Security)
/// Keeps them in the Keychain, on this device only, readable in the
/// background once the phone has been unlocked.
public struct KeychainCredentialStore: CredentialStore {
    private let service: String

    public init(service: String = (Bundle.main.bundleIdentifier ?? "app") + ".loopback") {
        self.service = service
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "session",
        ]
    }

    public func load() throws -> Credentials? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw LoopbackError.keychain(status) }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    public func save(_ credentials: Credentials) throws {
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(credentials),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(item as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw LoopbackError.keychain(status) }
    }

    public func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LoopbackError.keychain(status) }
    }
}
#endif

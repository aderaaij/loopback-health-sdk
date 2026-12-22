import Foundation

public struct Account: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let username: String
    public let displayName: String
    public let role: String
}

/// A token of the account: one per device or app that signed in.
public struct AccessToken: Decodable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let createdAt: Date
    public let lastUsedAt: Date?
    public let expiresAt: Date?
    /// "full", or "coach" for an AI assistant's.
    public let scope: String
}

struct LoginResponse: Decodable, Sendable {
    let token: String
    let tokenId: UUID
    let user: Account
}

/// A kind of health data the athlete can share or keep to themselves.
public enum DataDomain: String, Codable, CaseIterable, Sendable {
    /// Workouts. Always shared: without them there is nothing to coach.
    case training
    /// Sleep, resting heart rate, HRV, breathing, blood oxygen, wrist temperature.
    case recovery
    /// Weight, body composition, VO2 max.
    case body
    /// Steps and energy burned across the day.
    case activity
    /// Food and drink.
    case nutrition
}

extension LoopbackClient {
    /// What the server says about itself. Needs no token.
    public func health() async throws -> ServerHealth {
        let response = try await perform(
            .get, "api/health", accepting: [503], repeatable: true, timeout: 15, authenticated: false
        )
        guard let health = try? decode(response) as ServerHealth, health.isLoopbackServer else {
            throw LoopbackError.notALoopbackServer
        }
        return health
    }

    func login(username: String, password: String, deviceName: String) async throws -> LoginResponse {
        struct Body: Encodable { let username, password, deviceName: String }
        do {
            return try decode(await perform(
                .post, "api/auth/login",
                body: encode(Body(username: username, password: password, deviceName: deviceName)),
                repeatable: false, timeout: 20, authenticated: false, signalsUnauthorized: false
            ))
        } catch LoopbackError.unauthorized {
            throw LoopbackError.invalidCredentials
        }
    }

    func redeem(code: String, deviceName: String) async throws -> LoginResponse {
        struct Body: Encodable { let code, deviceName: String }
        let response = try await perform(
            .post, "api/auth/pairing/redeem", body: encode(Body(code: code, deviceName: deviceName)),
            accepting: [401, 422], repeatable: false, timeout: 20, authenticated: false
        )
        guard response.status < 400 else { throw LoopbackError.pairingCodeRejected }
        return try decode(response)
    }

    public func account() async throws -> Account {
        try await me().user
    }

    public func accessTokens() async throws -> [AccessToken] {
        try await me().tokens.elements
    }

    private struct Me: Decodable, Sendable {
        let user: Account
        let tokens: LossyList<AccessToken>
    }

    private func me() async throws -> Me {
        try await value(.get, "api/auth/me")
    }

    /// Fine when the token is gone already.
    func revokeToken(id: UUID) async throws {
        try await perform(
            .delete, "api/auth/tokens/\(id.uuidString.lowercased())",
            accepting: [404], repeatable: true, timeout: 15, signalsUnauthorized: false
        )
    }

    private struct Sharing: Codable, Sendable { let domains: [String] }

    /// Which kinds of data the athlete's AI coach may see.
    public func sharedDomains() async throws -> Set<DataDomain> {
        let sharing: Sharing = try await value(.get, "api/me/data-consent")
        return Set(sharing.domains.compactMap(DataDomain.init)).union([.training])
    }

    /// Replaces that choice, for the whole account and every app on it.
    ///
    /// It decides what the coach is shown. It deletes nothing, and it doesn't
    /// stop an app from uploading: `HealthSync.setSharing` does both.
    public func setSharedDomains(_ domains: Set<DataDomain>) async throws {
        let all = domains.union([.training])
        let body = Sharing(domains: DataDomain.allCases.filter(all.contains).map(\.rawValue))
        try await send(.put, "api/me/data-consent", body: encode(body))
    }
}

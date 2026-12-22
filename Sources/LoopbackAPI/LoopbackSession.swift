import Foundation
import Observation

/// Who is signed in, and to which server. Make one when the app starts and
/// keep it; SwiftUI views can observe it.
///
///     let session = LoopbackSession(store: KeychainCredentialStore())
///     try await session.signIn(server: "loopback.example.com", username: "sofia", password: "…")
///     let plans = try await session.client?.plans(status: "active")
@MainActor
@Observable
public final class LoopbackSession {
    public enum State: Equatable {
        case signedOut
        /// The server stopped accepting the token, and the athlete has to
        /// sign in again.
        case expired
        case signedIn(Account)
    }

    public private(set) var state: State = .signedOut
    /// Nil while nobody is signed in.
    public private(set) var client: LoopbackClient?
    /// Whether the server fits this version of the SDK, as of signing in or
    /// the last `refreshCompatibility`.
    public private(set) var compatibility: ServerCompatibility = .unknown

    public var account: Account? {
        if case .signedIn(let account) = state { account } else { nil }
    }

    /// The address of the server, to show in settings.
    public var server: URL? { credentials?.server }

    private var credentials: Credentials?
    /// Tells the current client's events from those of an earlier one.
    @ObservationIgnored private var generation = 0
    private let store: any CredentialStore
    private let app: AppIdentity
    private let transport: any LoopbackTransport

    /// Picks up the session the app had before.
    public init(
        store: any CredentialStore,
        app: AppIdentity = .current,
        transport: any LoopbackTransport = URLSessionTransport()
    ) {
        self.store = store
        self.app = app
        self.transport = transport
        try? restore()
    }

    /// Reads the stored session again. Only needed after a launch in the
    /// background on a phone that had not been unlocked yet.
    public func restore() throws {
        guard client == nil, let stored = try store.load() else { return }
        activate(stored)
    }

    // MARK: - Signing in

    /// - Parameter deviceName: how the athlete recognizes this token in the
    ///   dashboard, as in "Sofia's iPhone, My App".
    public func signIn(server: String, username: String, password: String, deviceName: String? = nil) async throws {
        let client = try await verifiedClient(ServerAddress.parse(server))
        let answer = try await client.login(
            username: username, password: password, deviceName: deviceName ?? app.name
        )
        try await finish(answer, on: client)
    }

    /// Signs in with the QR code from the dashboard. Show the athlete the
    /// link's address and account first.
    public func signIn(with link: PairingLink, deviceName: String? = nil) async throws {
        let client = try await verifiedClient(link.server)
        let answer = try await client.redeem(code: link.code, deviceName: deviceName ?? app.name)
        guard answer.user.username.lowercased() == link.username.lowercased() else {
            // Somebody else's code: health data would go to their account.
            await client.setToken(answer.token)
            try? await client.revokeToken(id: answer.tokenId)
            throw LoopbackError.pairingAccountMismatch
        }
        try await finish(answer, on: client)
    }

    /// Signs in with a token made in the dashboard. Signing out leaves such a
    /// token valid.
    public func signIn(server: String, token: String) async throws {
        let client = try await verifiedClient(ServerAddress.parse(server))
        await client.setToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
        let account = try await client.account()
        try finish(Credentials(
            server: await client.server, token: token.trimmingCharacters(in: .whitespacesAndNewlines), account: account
        ))
    }

    /// Revokes the token, when the server can be reached, and forgets the
    /// session either way.
    ///
    /// Stop a `HealthSync` first, so nothing is on its way.
    public func signOut() async {
        let (client, tokenId) = (client, credentials?.tokenId)
        forget(.signedOut)
        if let client, let tokenId { try? await client.revokeToken(id: tokenId) }
    }

    // MARK: - Address

    /// A second address of the same server, for when the first can't be
    /// reached. The token is sent there too.
    public func setFallback(_ address: String?) async throws {
        guard var credentials, let client else { return }
        credentials.fallback = try address.map(ServerAddress.parse)
        try store.save(credentials)
        self.credentials = credentials
        await client.setFallback(credentials.fallback)
    }

    @discardableResult
    public func refreshCompatibility() async -> ServerCompatibility {
        if let health = try? await client?.health() { compatibility = health.compatibility }
        return compatibility
    }

    // MARK: - Inside

    /// Asks the address what it is before a password or a code goes there.
    private func verifiedClient(_ server: URL) async throws -> LoopbackClient {
        let client = LoopbackClient(server: server, app: app, transport: transport)
        let health = try await client.health()
        guard health.isDatabaseAvailable else { throw LoopbackError.databaseUnavailable }
        compatibility = health.compatibility
        return client
    }

    private func finish(_ answer: LoginResponse, on client: LoopbackClient) async throws {
        try finish(Credentials(
            server: await client.server, token: answer.token, tokenId: answer.tokenId, account: answer.user
        ))
    }

    private func finish(_ credentials: Credentials) throws {
        try store.save(credentials)
        activate(credentials)
    }

    private func activate(_ credentials: Credentials) {
        generation += 1
        self.credentials = credentials
        client = LoopbackClient(
            server: credentials.server, fallback: credentials.fallback, token: credentials.token,
            app: app, transport: transport,
            onEvent: { [weak self, generation] event in
                Task { @MainActor in self?.handle(event, from: generation) }
            }
        )
        state = .signedIn(credentials.account)
    }

    private func handle(_ event: LoopbackClient.Event, from sender: Int) {
        // A late answer to an earlier session says nothing about this one.
        guard client != nil, sender == generation else { return }
        switch event {
        case .unauthorized:
            forget(.expired)
        case .addressUpgraded(let old, let new):
            guard var credentials else { return }
            if credentials.server == old { credentials.server = new }
            if credentials.fallback == old { credentials.fallback = new }
            self.credentials = credentials
            try? store.save(credentials)
        }
    }

    private func forget(_ next: State) {
        try? store.delete()
        credentials = nil
        client = nil
        state = next
    }
}

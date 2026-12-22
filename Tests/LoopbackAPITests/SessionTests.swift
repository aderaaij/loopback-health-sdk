import Foundation
import Testing
@testable import LoopbackAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
@Suite struct SessionTests {
    private let store = InMemoryCredentialStore()

    private func session(_ answer: @escaping StubTransport.Answer) -> (LoopbackSession, StubTransport) {
        let transport = StubTransport(answer)
        return (LoopbackSession(store: store, app: testApp, transport: transport), transport)
    }

    private nonisolated static func server(_ request: URLRequest) -> (Int, [String: String], String) {
        switch request.url?.path() {
        case "/api/health": (200, [:], healthy)
        case "/api/auth/login", "/api/auth/pairing/redeem": (200, [:], login)
        case "/api/auth/me": (200, [:], #"{"user":\#(sofia),"tokens":[]}"#)
        default: (204, [:], "")
        }
    }

    @Test func signsInAndIsStillSignedInNextTime() async throws {
        let (session, transport) = session(Self.server)
        try await session.signIn(server: "home.test", username: "sofia", password: "pw")
        #expect(session.account?.username == "sofia")
        #expect(session.compatibility == .compatible)
        // The address was checked before the password went out.
        #expect(transport.requests.map { $0.url?.path() } == ["/api/health", "/api/auth/login"])
        #expect(transport.requests.allSatisfy { $0.url?.scheme == "https" })

        let (next, _) = self.session(Self.server)
        #expect(next.account == session.account)
        #expect(next.client != nil)
    }

    @Test func aWrongPasswordIsNotAnExpiredSession() async {
        let (session, _) = session { request in
            request.url?.path() == "/api/health" ? (200, [:], healthy) : (401, [:], "{}")
        }
        await #expect(throws: LoopbackError.invalidCredentials) {
            try await session.signIn(server: "home.test", username: "sofia", password: "no")
        }
        #expect(session.state == .signedOut)
        #expect(store.load() == nil)
    }

    @Test func sendsNoPasswordToSomethingElse() async {
        let (session, transport) = session { _ in (200, [:], "<html>") }
        await #expect(throws: LoopbackError.notALoopbackServer) {
            try await session.signIn(server: "home.test", username: "sofia", password: "pw")
        }
        #expect(transport.requests.count == 1)
    }

    @Test func givesBackATokenForAnotherAccount() async throws {
        let (session, transport) = session(Self.server)
        let link = try #require(PairingLink("https://loopback.ardenlab.dev/connect/#server=https%3A%2F%2Fhome.test&user=mallory&code=abc"))
        await #expect(throws: LoopbackError.pairingAccountMismatch) { try await session.signIn(with: link) }
        #expect(session.account == nil)
        #expect(transport.requests.last?.httpMethod == "DELETE")
        #expect(transport.requests.last?.token == "Bearer fresh")
    }

    @Test func signingOutRevokesTheToken() async throws {
        let (session, transport) = session(Self.server)
        try await session.signIn(server: "home.test", username: "sofia", password: "pw")
        await session.signOut()
        #expect(session.state == .signedOut)
        #expect(store.load() == nil)
        #expect(transport.requests.last?.url?.path() == "/api/auth/tokens/7f9619ff-8b86-d011-b42d-00c04fc964ff")
    }

    @Test func aPastedTokenIsNotRevoked() async throws {
        let (session, transport) = session(Self.server)
        try await session.signIn(server: "home.test", token: " pasted ")
        #expect(store.load()?.token == "pasted")
        await session.signOut()
        #expect(!transport.requests.contains { $0.httpMethod == "DELETE" })
    }

    @Test func expiresWhenTheServerRefusesTheToken() async throws {
        let (session, _) = session { request in
            request.url?.path() == "/api/plans" ? (401, [:], "{}") : Self.server(request)
        }
        try await session.signIn(server: "home.test", username: "sofia", password: "pw")
        _ = try? await session.client?.plans()
        for _ in 0..<100 where session.state != .expired { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.state == .expired)
        #expect(store.load() == nil)
    }
}

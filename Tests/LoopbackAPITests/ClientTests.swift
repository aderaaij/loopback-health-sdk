import Foundation
import Synchronization
import Testing
@testable import LoopbackAPI
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct ClientTests {
    private func client(
        fallback: URL? = nil, _ transport: StubTransport, onEvent: (@Sendable (LoopbackClient.Event) -> Void)? = nil
    ) -> LoopbackClient {
        LoopbackClient(server: home, fallback: fallback, token: "secret", app: testApp, transport: transport, onEvent: onEvent)
    }

    @Test func sendsTheTokenAndNamesTheApp() async throws {
        let transport = StubTransport { _ in (200, [:], "[]") }
        _ = try await client(transport).plans(status: "active")
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "http://home.test:8001/api/plans?status=active")
        #expect(request.token == "Bearer secret")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "My-Run-App/1.2 LoopbackHealthSDK/\(LoopbackSDK.version)")
    }

    @Test func healthNeedsNoToken() async throws {
        let transport = StubTransport { _ in (200, [:], healthy) }
        #expect(try await client(transport).health().compatibility == .compatible)
        #expect(transport.requests.first?.token == nil)
    }

    @Test func anotherServiceIsNoLoopbackServer() async {
        let transport = StubTransport { _ in (200, [:], "<html>") }
        await #expect(throws: LoopbackError.notALoopbackServer) { try await client(transport).health() }
    }

    @Test func aRefusedTokenIsReported() async {
        let events = Events()
        let transport = StubTransport { _ in (401, [:], "{}") }
        await #expect(throws: LoopbackError.unauthorized) {
            try await client(transport, onEvent: events.add).plans()
        }
        #expect(events.all == [.unauthorized])
    }

    @Test func passesOnTheServersExplanation() async {
        let transport = StubTransport { _ in (409, [:], #"{"detail":"Workout id belongs to another user"}"#) }
        await #expect(throws: LoopbackError.server(status: 409, detail: "Workout id belongs to another user")) {
            try await client(transport).plans()
        }
    }

    // MARK: Redirects

    @Test func neverSendsTheTokenToAnotherHost() async {
        let transport = StubTransport { _ in (308, ["Location": "https://elsewhere.test/api/plans"], "") }
        await #expect(throws: LoopbackError.redirected(to: URL(string: "https://elsewhere.test")!)) {
            try await client(transport).plans()
        }
        #expect(transport.requests.count == 1)
    }

    @Test func neverGoesFromHTTPSToHTTP() async {
        let transport = StubTransport { _ in (302, ["Location": "http://away.test/api/plans"], "") }
        let client = LoopbackClient(server: away, token: "secret", app: testApp, transport: transport)
        await #expect(throws: LoopbackError.self) { try await client.plans() }
        #expect(transport.requests.count == 1)
    }

    @Test func movesToHTTPSOnTheSameHost() async throws {
        let events = Events()
        let transport = StubTransport { request in
            request.url?.scheme == "https"
                ? (200, [:], "[]")
                : (301, ["Location": "https://home.test/api/plans"], "")
        }
        let client = client(transport, onEvent: events.add)
        _ = try await client.plans()
        _ = try await client.plans()
        #expect(transport.requests.map { $0.url?.scheme } == ["http", "https", "https"])
        #expect(transport.requests.allSatisfy { $0.token == "Bearer secret" })
        #expect(events.all == [.addressUpgraded(from: home, to: URL(string: "https://home.test")!)])
    }

    @Test func aRedirectKeepsTheMethodAndTheBody() async throws {
        let transport = StubTransport { request in
            request.url?.scheme == "https"
                ? (200, [:], #"{"upserted":1}"#)
                : (301, ["Location": "https://home.test/api/nutrition"], "")
        }
        try await client(transport).upload([DailyNutrition(date: CalendarDay("2026-03-01")!)])
        #expect(transport.requests.last?.httpMethod == "POST")
        #expect(transport.requests.last?.json != nil)
    }

    // MARK: Fallback

    @Test func triesTheFallbackAndStaysThere() async throws {
        let transport = StubTransport { request in
            if request.url?.host() == "home.test" { throw URLError(.cannotFindHost) }
            return (200, [:], "[]")
        }
        let client = client(fallback: away, transport)
        _ = try await client.plans()
        _ = try await client.plans()
        #expect(transport.requests.map { $0.url?.host() } == ["home.test", "away.test", "away.test"])
    }

    @Test func doesNotRepeatWhatMayHaveArrived() async {
        let transport = StubTransport { _ in throw URLError(.timedOut) }
        let client = client(fallback: away, transport)
        await #expect(throws: LoopbackError.unreachable(.timedOut)) {
            try await client.addPlanNote(.preference, summary: "Runs in the morning")
        }
        #expect(transport.requests.count == 1)
        await #expect(throws: LoopbackError.unreachable(.timedOut)) { try await client.plans() }
        #expect(transport.requests.count == 3)
    }

    // MARK: Shapes

    @Test func aPlanItCannotReadCostsOnlyThatPlan() async throws {
        let good = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"10K","activity_type":"running","status":"active","start_date":"2026-03-02","end_date":null,"description":null,"metadata":{"weekly_km":30,"phases":[{"name":"Base","weeks":[1]}]},"progress":{"runs_total":4,"runs_completed":1,"runs_skipped":0,"runs_remaining":3}}"#
        let transport = StubTransport { _ in (200, [:], "[\(good),{\"name\":3}]") }
        let plans = try await client(transport).plans()
        #expect(plans.count == 1)
        #expect(plans.first?.progress?.runsRemaining == 3)
        #expect(plans.first?.startDate == CalendarDay(year: 2026, month: 3, day: 2))
        // The coach's own keys stay as written.
        #expect(plans.first?.metadata?["weekly_km"]?.number == 30)
    }

    @Test func anUnreadableAnswerDoesNotQuoteItsValues() async {
        let transport = StubTransport { _ in (200, [:], #"{"id":"sofia-weighs-60"}"#) }
        do {
            _ = try await client(transport).plan(id: UUID())
            Issue.record("should have thrown")
        } catch {
            #expect("\(error)".contains("60") == false)
        }
    }

    @Test func aPlusInADateSurvivesTheQuery() async throws {
        let transport = StubTransport { _ in (200, [:], "[]") }
        try await client(transport).send(.get, "api/x", query: ["from": "2026-03-01T00:00:00+01:00"])
        #expect(transport.requests.first?.url?.query(percentEncoded: true)?.contains("%2B01:00") == true)
    }

    @Test func splitsALargeUpload() async throws {
        let transport = StubTransport { _ in (200, [:], #"{"received":1,"stored":7,"days_updated":[]}"#) }
        let start = Date(timeIntervalSince1970: 1_770_000_000)
        let samples = (0..<4500).compactMap {
            SleepSample(
                start: start.addingTimeInterval(Double($0) * 60), end: start.addingTimeInterval(Double($0) * 60 + 30),
                stage: .core, source: "test"
            )
        }
        #expect(try await client(transport).upload(samples, timeZone: .gmt) == 21)
        #expect(transport.requests.count == 3)
    }
}

final class Events: Sendable {
    private let events = Mutex<[LoopbackClient.Event]>([])
    var all: [LoopbackClient.Event] { events.withLock { $0 } }
    @Sendable func add(_ event: LoopbackClient.Event) { events.withLock { $0.append(event) } }
}

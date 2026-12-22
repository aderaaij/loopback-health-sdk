import Foundation
import Testing
@testable import LoopbackAPI

private let environment = ProcessInfo.processInfo.environment

/// The requests against a real server, so a change on either side shows.
/// They make an athlete with the admin's account: use a server that is thrown
/// away.
///
///     LOOPBACK_TEST_SERVER=http://127.0.0.1:8001 \
///     LOOPBACK_TEST_ADMIN=… LOOPBACK_TEST_PASSWORD=… swift test --filter ServerContractTests
@MainActor
@Suite(.enabled(if: environment["LOOPBACK_TEST_SERVER"] != nil), .serialized)
struct ServerContractTests {
    private static let server = environment["LOOPBACK_TEST_SERVER"] ?? ""

    private static func newSession() -> LoopbackSession {
        LoopbackSession(store: InMemoryCredentialStore(), app: AppIdentity(name: "Contract-Tests", version: "1"))
    }

    private static let athlete = (
        name: "athlete-" + UUID().uuidString.prefix(8).lowercased(), password: UUID().uuidString
    )
    /// One for all tests: the server allows five sign-ins a minute.
    private static let shared = newSession()

    private static func signIn(_ session: LoopbackSession) async throws {
        try await session.signIn(server: server, username: athlete.name, password: athlete.password)
    }

    /// Signed in as an athlete made for this run.
    private func signIn() async throws -> LoopbackClient {
        if Self.shared.client == nil {
            let admin = Self.newSession()
            try await admin.signIn(
                server: Self.server, username: environment["LOOPBACK_TEST_ADMIN"] ?? "",
                password: environment["LOOPBACK_TEST_PASSWORD"] ?? ""
            )
            let client = try #require(admin.client)
            try await client.send(.post, "api/admin/users", body: client.encode([
                "username": Self.athlete.name, "password": Self.athlete.password, "displayName": "Athlete",
            ]))
            await admin.signOut()
            try await Self.signIn(Self.shared)
        }
        return try #require(Self.shared.client)
    }

    private let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 7200).rounded(.down))

    @Test func signsInAndOut() async throws {
        _ = try await signIn()
        let session = Self.newSession()
        try await Self.signIn(session)
        let client = try #require(session.client)
        #expect(session.compatibility == .compatible)
        #expect(try await client.account() == session.account)
        #expect(try await client.accessTokens().contains { $0.scope == "full" })
        await session.signOut()
        await #expect(throws: LoopbackError.unauthorized) { try await client.account() }
    }

    @Test func signsInWithACodeOnce() async throws {
        struct Code: Decodable, Sendable { let code: String }
        let code = try await signIn().value(.post, "api/auth/pairing", as: Code.self).code
        var parts = URLComponents()
        parts.queryItems = [
            URLQueryItem(name: "server", value: Self.server),
            URLQueryItem(name: "user", value: Self.athlete.name), URLQueryItem(name: "code", value: code),
        ]
        let link = try #require(PairingLink("https://loopback.ardenlab.dev/connect/#" + (parts.percentEncodedQuery ?? "")))
        let session = Self.newSession()
        try await session.signIn(with: link)
        #expect(session.account == Self.shared.account)
        await session.signOut()
        await #expect(throws: LoopbackError.pairingCodeRejected) { try await session.signIn(with: link) }
    }

    @Test func refusesAWrongPassword() async throws {
        await #expect(throws: LoopbackError.invalidCredentials) {
            try await Self.newSession().signIn(server: Self.server, username: "nobody", password: "wrong")
        }
    }

    @Test func plansASessionAndCountsAWorkoutForIt() async throws {
        let client = try await signIn()
        let planned = try await client.planSession(SessionComposition(
            displayName: "Easy 5", scheduledDate: start.addingTimeInterval(86400),
            blocks: [.init(steps: [.init(purpose: "work", goal: .init(type: "distance", value: 5, unit: "kilometers"))])]
        ))
        let pending = try #require(try await client.pendingSessions().first { $0.id == planned.id })
        #expect(pending.blocks.first?.steps.first?.goal.value == 5)
        try await client.confirmDelivery(ofSession: planned.id)
        #expect(try await !client.pendingSessions().contains { $0.id == planned.id })
        #expect(try await client.deliveredSessions(from: start).contains { $0.id == planned.id })
        #expect(try await client.calendar().contains { $0.queueId == planned.id })

        var run = WorkoutUpload(
            id: UUID(), activityType: "running", startDate: start, endDate: start.addingTimeInterval(1800), duration: 1790
        )
        run.totalDistance = 5000
        run.planWorkoutId = planned.id
        run.timeZone = "Europe/Lisbon"
        run.vo2Max = 48
        run.heartRateAfter1Min = 120
        run.samples.heartRate = [Sample(timestamp: start, value: 140)]
        run.samples.route = [RoutePoint(timestamp: start, latitude: 38.7, longitude: -9.1, altitude: 3)]
        run.samples.metadata = ["HKIndoorWorkout": "0", "snake_key": "kept"]
        let stored = try await client.upload(run)
        #expect(stored.planWorkoutId == planned.id)
        #expect(stored.timeZone == "Europe/Lisbon")
        #expect(stored.vo2Max == 48)
        #expect(stored.startDate == start)
        #expect(stored.localDate != nil)

        let samples = try await client.samples(ofWorkout: run.id)
        #expect(samples.heartRate == run.samples.heartRate)
        #expect(samples.route == run.samples.route)
        #expect(samples.metadata == run.samples.metadata)
        #expect(try await client.workoutContext(id: run.id).queueItem?.title == "Easy 5")
        #expect(try await client.workouts(from: start.addingTimeInterval(-1), limit: 200).contains { $0.id == run.id })
        #expect(try await client.workoutSummary(by: .week, activityType: "running").first?.firstDay != nil)

        try await client.setStatus(.completed, ofSession: planned.id)
        try await client.linkWorkout(run.id, toSession: nil)
        #expect(try await client.workout(id: run.id).planWorkoutId == nil)
        // The athlete's own choice outlives an upload.
        #expect(try await client.upload(run).planWorkoutId == nil)
        try await client.deleteWorkout(id: run.id)
        try await client.deleteWorkout(id: run.id)
    }

    @Test func keepsDaysOfHealthData() async throws {
        let client = try await signIn()
        let day = CalendarDay("2026-01-15")!
        var metrics = DailyMetrics(date: day)
        metrics.restingHeartRate = 48
        metrics.hrvSdnn = 61.5
        metrics.vo2Max = 50
        metrics.steps = 9000
        metrics.spo2 = 97
        metrics.wristTemperature = 35.6
        try await client.upload([metrics])
        // What is left out does not wipe what was there.
        var more = DailyMetrics(date: day)
        more.weight = 60
        try await client.upload([more])
        let stored = try #require(try await client.dailyMetrics(from: day, to: day).first)
        #expect(stored.restingHeartRate == 48 && stored.hrvSdnn == 61.5 && stored.vo2Max == 50)
        #expect(stored.steps == 9000 && stored.spo2 == 97 && stored.wristTemperature == 35.6 && stored.weight == 60)

        var food = DailyNutrition(date: day)
        food.energyKcal = 2300
        food.saturatedFatG = 12
        food.micros = ["iron_mg": 14]
        food.sources = ["Food App"]
        food.partial = false
        try await client.upload([food])
        #expect(try await client.nutrition(from: day, to: day) == [food])
    }

    @Test func keepsEachSleepSampleOnce() async throws {
        let client = try await signIn()
        let night = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 40000).rounded(.down))
        let samples = [SleepStage.core, .deep, .inBed].enumerated().compactMap { index, stage in
            SleepSample(
                start: night.addingTimeInterval(Double(index) * 3600),
                end: night.addingTimeInterval(Double(index + 1) * 3600), stage: stage, source: "test"
            )
        }
        #expect(try await client.upload(samples, timeZone: .gmt) == 3)
        #expect(try await client.upload(samples, timeZone: .gmt) == 0)
    }

    @Test func remembersWhatIsShared() async throws {
        let client = try await signIn()
        try await client.setSharedDomains([.recovery])
        #expect(try await client.sharedDomains() == [.training, .recovery])
        try await client.setSharedDomains(Set(DataDomain.allCases))
        #expect(try await client.sharedDomains() == Set(DataDomain.allCases))
    }

    @Test func readsAPlanAndLeavesANote() async throws {
        let client = try await signIn()
        let plan = try await client.value(
            .post, "api/plans",
            body: Data(#"{"name":"10K","activityType":"running","startDate":"2026-12-01","endDate":"2027-01-31","metadata":{"weekly_km":30,"goals":[{"type":"race","name":"City 10K","date":"2027-01-31","priority":"A"}]}}"#.utf8),
            as: TrainingPlan.self
        )
        let read = try await client.plan(id: plan.id)
        #expect(read.metadata?["weekly_km"]?.number == 30)
        #expect(read.races?.first?.date == CalendarDay("2027-01-31"))
        #expect(try await client.plans().contains { $0.id == plan.id })
        #expect(try await client.sessions(ofPlan: plan.id).isEmpty)

        let note = try await client.addPlanNote(.lifeContext, summary: "Travels in January", plan: plan.id)
        #expect(note.planId == plan.id)
        #expect(try await client.planNotes().contains { $0.id == note.id && $0.kind == .lifeContext })
        try await client.completePlan(id: plan.id, feedback: "Good", rating: 4)
        #expect(try await client.plan(id: plan.id).status == "completed")
    }

    @Test func handsOverTheCoachsChanges() async throws {
        let client = try await signIn()
        let session = SessionComposition(
            displayName: "Tempo", scheduledDate: start.addingTimeInterval(2 * 86400),
            blocks: [.init(steps: [.init(purpose: "work", goal: .init(type: "time", value: 20, unit: "minutes"))])]
        )
        let planned = try await client.planSession(session)
        try await client.confirmDelivery(ofSession: planned.id)
        let item = try #require(WatchInventoryItem(
            id: planned.id, displayName: "Tempo", date: DateComponents(year: 2026, month: 12, day: 24), complete: false
        ))
        try await client.reportWatchInventory([item])

        let composition = try JSONDecoder().decode(JSONValue.self, from: client.encode(session))
        try await client.send(.post, "api/workouts/actions", body: client.encode(JSONValue.object([
            "workoutId": .string(planned.id.uuidString), "action": .string("edit"), "composition": composition,
        ])))
        let change = try #require(try await client.sessionChanges().first { $0.workoutId == planned.id })
        #expect(change.composition?.id == planned.id)
        try await client.confirm(change)
        #expect(try await !client.sessionChanges().contains { $0.id == change.id })
    }

    @Test func aServerWithoutAnEndpointIsNotMisread() async throws {
        let client = try await signIn()
        await #expect(throws: LoopbackError.self) { try await client.value(.get, "api/not-there", as: [Workout].self) }
    }
}

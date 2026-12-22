#if os(iOS)
import HealthKit
import LoopbackAPI

/// Says which planned session a workout was, or nil. `WatchSchedule` in
/// LoopbackWorkouts has one for sessions started from the watch.
public typealias SessionMatcher = @Sendable (HKWorkout) async -> UUID?

/// Keeps the server up to date with Apple Health, for one signed-in account.
///
///     let sync = HealthSync(client: client, account: account.id)
///     await sync.setSharing([.training, .recovery])
///     try await sync.requestAuthorization()
///     await sync.start()
///
/// Make it and call `start` each time the app launches, as early as you can:
/// iOS also launches the app in the background for new Health data, and hands
/// it over only to an app that is listening. Sending is safe to repeat; the
/// server keeps one of everything.
///
/// One app per account should do this. Two would overwrite each other's
/// choice of what is shared.
public actor HealthSync {
    private let client: LoopbackClient
    private let reader: HealthReader
    private let matcher: SessionMatcher?
    private let historyMonths: Int
    private let file: StateFile<SyncState>
    private var state: SyncState

    private var observers: [(query: HKObserverQuery, type: HKSampleType)] = []
    private var isStarted = false
    private var waiting: Set<SyncReport.Part> = []
    private var running: Task<SyncReport, Never>?
    private var listening: Task<Void, Never>?
    private var watchers: [UUID: AsyncStream<SyncReport>.Continuation] = [:]

    /// What the last round did, since the app was started.
    public private(set) var lastReport: SyncReport?

    /// - Parameters:
    ///   - account: `Account.id`. What was sent is remembered per account.
    ///   - historyMonths: how far back the first sync goes.
    ///   - matcher: links workouts to planned sessions. Without one the
    ///     athlete does that in the dashboard.
    public init(
        client: LoopbackClient, account: UUID, historyMonths: Int = 12,
        reader: HealthReader = HealthReader(), matcher: SessionMatcher? = nil
    ) {
        self.client = client
        self.reader = reader
        self.matcher = matcher
        self.historyMonths = max(1, historyMonths)
        file = StateFile(name: "health-sync", account: account)
        state = file.load() ?? SyncState()
    }

    // MARK: - What is shared

    /// The kinds of data this app reads and sends. Only training until the
    /// athlete chose more.
    public var sharing: Set<DataDomain> { state.sharing }

    /// Changes what is shared, here and on the server, where it decides what
    /// the coach sees. A domain left out is no longer read, and what was sent
    /// before stays on the server.
    ///
    /// Call `requestAuthorization` after adding one. If the server can't be
    /// told this throws; the phone follows the new choice in any case.
    public func setSharing(_ domains: Set<DataDomain>) async throws {
        let domains = domains.union([.training])
        let removed = state.sharing.subtracting(domains)
        state.sharing = domains
        if !removed.isEmpty {
            // A round under way may be reading what is no longer shared.
            running?.cancel()
            _ = await running?.value
        }
        // Shared again later, the months in between are owed.
        for domain in removed { state.forgetHistory(of: domain) }
        save()
        if isStarted { await listen() }
        try await client.setSharedDomains(domains)
    }

    /// Asks for what is shared. iOS shows its sheet only for what it hasn't
    /// asked about before, so calling this again costs nothing. It does not
    /// say what the athlete answered: iOS never tells.
    public func requestAuthorization() async throws {
        let types = state.sharing.reduce(into: Set<HKObjectType>()) { $0.formUnion($1.healthTypes) }
        let store = reader.store
        let isNew = try await store.statusForAuthorizationRequest(toShare: [], read: types) == .shouldRequest
        try await store.requestAuthorization(toShare: [], read: types)
        guard isNew else { return }
        // Until now Health answered "nothing", which says nothing.
        for domain in state.sharing where state.history[domain] != .done { state.forgetHistory(of: domain) }
        save()
        // And it turned away listeners that came before the question.
        if isStarted { await listen() }
    }

    // MARK: - Running

    /// Listens for new Health data, also in the background, and syncs now.
    ///
    /// The app needs the HealthKit capability with Background Delivery.
    public func start() async {
        isStarted = true
        await listen()
        await sync()
    }

    /// Stops listening and drops what is on its way. Call it before signing
    /// out.
    public func stop() async {
        isStarted = false
        await listen()
        waiting = []
        running?.cancel()
        _ = await running?.value
        for watcher in watchers.values { watcher.finish() }
        watchers = [:]
    }

    /// `stop`, and forgets what was sent for this account.
    public func reset() async {
        await stop()
        state = SyncState()
        file.delete()
    }

    /// Reports of each round from now on.
    public func reports() -> AsyncStream<SyncReport> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: SyncReport.self, bufferingPolicy: .bufferingNewest(10))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.forgetWatcher(id) }
        }
        watchers[id] = continuation
        return stream
    }

    private func forgetWatcher(_ id: UUID) {
        watchers[id] = nil
    }

    /// Sends what is new. A call during a round joins it, and what it asked
    /// for is looked at once more.
    @discardableResult
    public func sync(_ parts: Set<SyncReport.Part> = Set(SyncReport.Part.allCases)) async -> SyncReport {
        waiting.formUnion(parts)
        if let running { return await running.value }
        let round = Task { await work() }
        running = round
        return await round.value
    }

    /// Sends every workout and the whole history again, to repair a server
    /// that lost some.
    @discardableResult
    public func resendEverything() async -> SyncReport {
        for id in state.workouts.keys { state.workouts[id]?.sendAgainAfter = .distantPast }
        state.knowsServerWorkouts = false
        state.history = [:]
        state.sleepAnchor = nil
        save()
        return await sync()
    }

    private func work() async -> SyncReport {
        var report = SyncReport()
        while !waiting.isEmpty, !Task.isCancelled {
            let parts = waiting
            waiting = []
            var round = SyncReport()
            // Each on its own: a food app's trouble must not hold up a run.
            for part in SyncReport.Part.allCases where parts.contains(part) && !Task.isCancelled {
                do {
                    switch part {
                    case .workouts: try await syncWorkouts(&round)
                    case .dailyMetrics: try await syncMetrics(&round)
                    case .sleep: try await syncSleep(&round)
                    case .nutrition: try await syncNutrition(&round)
                    }
                } catch {
                    note(error, in: part, &round)
                }
            }
            save()
            round.finishedAt = Date()
            report.add(round)
        }
        running = nil
        lastReport = report
        // Asked for while this round was being called off.
        if isStarted, !waiting.isEmpty { Task { await sync([]) } }
        for watcher in watchers.values { watcher.yield(report) }
        return report
    }

    private func note(_ error: any Error, in part: SyncReport.Part, _ report: inout SyncReport) {
        if error is CancellationError { return }
        if Self.isLocked(error) { report.wasLocked = true; return }
        report.failures.append(.init(
            part: part, message: error.localizedDescription, isTemporary: (error as? LoopbackError)?.isTemporary ?? false
        ))
    }

    private static func isLocked(_ error: any Error) -> Bool {
        (error as? HKError)?.code == .errorDatabaseInaccessible
    }

    // MARK: - Workouts

    private func syncWorkouts(_ report: inout SyncReport) async throws {
        let now = Date()
        let start = historyStart(now)
        try await learnServerWorkouts(since: start)

        for workout in try await reader.workouts(since: start) where state.shouldSend(workout.uuid, now: now) {
            try Task.checkCancellation()
            do {
                var upload = try await reader.details(of: workout, includesVO2Max: state.sharing.contains(.body))
                if let session = state.workouts[workout.uuid]?.session {
                    upload.planWorkoutId = session
                } else {
                    upload.planWorkoutId = await matcher?(workout)
                }
                let stored = try await client.upload(upload)
                if let session = stored.planWorkoutId, state.workouts[workout.uuid]?.session != session {
                    // The server may know the session as done already.
                    try? await client.setStatus(.completed, ofSession: session)
                }
                state.noteSent(workout.uuid, ended: workout.endDate, session: stored.planWorkoutId, now: now)
                save()
                report.workoutsSent += 1
            } catch {
                // One workout the server refuses must not keep the rest
                // back. Anything else would go wrong for the next one too.
                guard case LoopbackError.server(let status, _) = error, status < 500 else { throw error }
                note(error, in: .workouts, &report)
            }
        }
    }

    /// Reads which workouts the server has before sending any. An athlete
    /// who comes from another app has a year of them there, with links to
    /// their plan, and sending those as new would undo the links.
    private func learnServerWorkouts(since start: Date) async throws {
        guard !state.knowsServerWorkouts else { return }
        var offset = 0
        while true {
            let page = try await client.workouts(from: start, limit: 200, offset: offset)
            for workout in page {
                state.workouts[workout.id, default: .init()].session = workout.planWorkoutId
            }
            offset += 200
            // Not "fewer than 200": a workout that can't be read is left out.
            if page.isEmpty { break }
        }
        state.knowsServerWorkouts = true
        save()
    }

    // MARK: - Days

    private func syncMetrics(_ report: inout SyncReport) async throws {
        let domains = state.sharing.intersection([.recovery, .body, .activity])
        guard !domains.isEmpty else { return }
        let now = Date()

        let owed = domains.filter(state.needsHistory)
        if !owed.isEmpty {
            let days = try await reader.dailyMetrics(from: historyStart(now), to: now, domains: owed)
            try await client.upload(days)
            report.metricDaysSent += days.count
            for domain in owed where domain != .recovery {
                state.noteHistory(domain, found: days.contains { $0.hasValues(in: domain) })
            }
            // Recovery is only done when its sleep is: see syncSleep.
        }
        let start = SyncState.windowStart(lastSync: state.metricsSyncedAt, now: now, calendar: reader.calendar)
        let days = try await reader.dailyMetrics(from: start, to: now, domains: domains)
        try await client.upload(days)
        report.metricDaysSent += days.count
        state.metricsSyncedAt = now
    }

    private func syncNutrition(_ report: inout SyncReport) async throws {
        guard state.sharing.contains(.nutrition) else { return }
        let now = Date()
        let needsHistory = state.needsHistory(.nutrition)
        let start = needsHistory
            ? historyStart(now)
            : SyncState.windowStart(lastSync: state.nutritionSyncedAt, now: now, calendar: reader.calendar)
        let days = try await reader.nutrition(from: start, to: now, now: now)
        try await client.upload(days)
        report.nutritionDaysSent += days.count
        if needsHistory { state.noteHistory(.nutrition, found: !days.isEmpty) }
        state.nutritionSyncedAt = now
    }

    private func syncSleep(_ report: inout SyncReport) async throws {
        guard state.sharing.contains(.recovery) else { return }
        let now = Date()
        // The last nights by date, every time: nothing remembered here can
        // keep them from arriving.
        let needsHistory = state.needsHistory(.recovery)
        let recent = reader.calendar.date(byAdding: .day, value: -3, to: now) ?? now
        let samples = try await reader.sleep(
            from: needsHistory ? historyStart(now) : reader.calendar.startOfDay(for: recent), to: now
        )
        report.newSleepSamples += try await client.upload(samples)
        if needsHistory { state.noteHistory(.recovery, found: !samples.isEmpty) }

        // And what reached Health late, from any night.
        let late = try await reader.newSleep(since: state.sleepAnchor)
        report.newSleepSamples += try await client.upload(late.samples)
        // Only now: a failed upload is read again.
        state.sleepAnchor = late.anchor
    }

    private func historyStart(_ now: Date) -> Date {
        let calendar = reader.calendar
        return calendar.startOfDay(for: calendar.date(byAdding: .month, value: -historyMonths, to: now) ?? now)
    }

    private func save() {
        // Not worth stopping for: at worst something is sent twice.
        try? file.save(state)
    }

    // MARK: - Listening

    /// Listens to what is shared now, or to nothing when stopped. One at a
    /// time: a slow one that turns delivery off must not undo the next.
    private func listen() async {
        let before = listening
        let task = Task {
            await before?.value
            await listenAnew()
        }
        listening = task
        await task.value
    }

    private func listenAnew() async {
        await silence()
        guard isStarted, HKHealthStore.isHealthDataAvailable() else { return }
        for domain in state.sharing {
            for (type, frequency) in domain.observedTypes {
                let parts = Self.parts(of: domain, type)
                let query = HKObserverQuery(sampleType: type, predicate: nil) { [weak self] _, completion, error in
                    let done = Completion(call: completion)
                    guard error == nil else { done.call(); return }
                    Task {
                        await self?.sync(parts)
                        // iOS stops waking an app that doesn't call this.
                        done.call()
                    }
                }
                reader.store.execute(query)
                observers.append((query, type))
                try? await reader.store.enableBackgroundDelivery(for: type, frequency: frequency)
            }
        }
    }

    private func silence() async {
        let old = observers
        observers = []
        for (query, type) in old {
            reader.store.stop(query)
            try? await reader.store.disableBackgroundDelivery(for: type)
        }
    }

    private static func parts(of domain: DataDomain, _ type: HKSampleType) -> Set<SyncReport.Part> {
        switch domain {
        case .training: [.workouts]
        case .recovery: type == HKCategoryType(.sleepAnalysis) ? [.sleep, .dailyMetrics] : [.dailyMetrics]
        case .body, .activity: [.dailyMetrics]
        case .nutrition: [.nutrition]
        }
    }
}

/// Health's callback may be called from anywhere, and says so nowhere.
private struct Completion: @unchecked Sendable {
    let call: HKObserverQueryCompletionHandler
}

extension DailyMetrics {
    func hasValues(in domain: DataDomain) -> Bool {
        switch domain {
        case .recovery:
            restingHeartRate != nil || hrvSdnn != nil || respiratoryRate != nil || spo2 != nil || wristTemperature != nil
        case .body: weight != nil || bodyFatPercentage != nil || leanBodyMass != nil || vo2Max != nil
        case .activity: steps != nil || activeEnergyBurned != nil || basalEnergyBurned != nil
        case .training, .nutrition: false
        }
    }
}
#endif

#if os(iOS)
import HealthKit
import LoopbackAPI
@preconcurrency import WorkoutKit

/// Puts the sessions of the plan on the athlete's Apple Watch, where the
/// Workout app runs them, and keeps up with what the coach changes.
///
///     let watch = WatchSchedule(client: client, account: account.id)
///     if await watch.requestAuthorization() { try await watch.sync() }
///
/// Call `sync` when the app opens. One app per account should do this: a
/// session is handed out once.
public actor WatchSchedule {
    public enum Failure: Error, Sendable {
        /// The athlete hasn't allowed the app to schedule workouts.
        case notAuthorized
    }

    public struct Report: Sendable, Equatable {
        public internal(set) var added = 0
        public internal(set) var changed = 0
        public internal(set) var removed = 0
        /// Sessions that wait until nearer ones are done. The watch holds a
        /// limited number.
        public internal(set) var waitingForRoom = 0
    }

    private struct State: Codable, Sendable {
        /// The day each session was scheduled for, which taking one off
        /// needs exactly. The schedule can hand back another form of it.
        var dates: [UUID: DateComponents] = [:]
    }

    private let client: LoopbackClient
    private let calendar: Calendar
    private let file: StateFile<State>
    private var state: State
    private var running: Task<Report, any Error>?
    private var scheduler: WorkoutScheduler { .shared }

    public init(client: LoopbackClient, account: UUID, calendar: Calendar = .current) {
        self.client = client
        self.calendar = calendar
        file = StateFile(name: "watch-schedule", account: account)
        state = file.load() ?? State()
    }

    /// Asks to schedule workouts. False when the athlete said no, or before.
    public nonisolated func requestAuthorization() async -> Bool {
        await WorkoutScheduler.shared.requestAuthorization() == .authorized
    }

    /// Whether the athlete has allowed it, without asking.
    public nonisolated var isAuthorized: Bool {
        get async { await WorkoutScheduler.shared.authorizationState == .authorized }
    }

    /// What the watch holds for this app, finished sessions included.
    public func sessions() async -> [ScheduledWorkoutPlan] {
        await scheduler.scheduledWorkouts
    }

    // MARK: - Syncing

    /// Brings the watch in line with the plan: applies the coach's changes,
    /// adds new sessions, and puts back those this phone lacks. A call while
    /// one is running joins it.
    @discardableResult
    public func sync() async throws -> Report {
        if let running { return try await running.value }
        let task = Task { try await work() }
        running = task
        defer { running = nil }
        return try await task.value
    }

    private func work() async throws -> Report {
        // Without permission the schedule reads as empty and scheduling does
        // nothing, so the server would be told things that aren't so.
        guard await isAuthorized else { throw Failure.notAuthorized }
        var report = Report()

        for change in try await client.sessionChanges() {
            if change.action == "delete" {
                if await takeOff(change.workoutId) { report.removed += 1 }
            } else if let session = change.composition {
                guard await put(session) else { report.waitingForRoom += 1; continue }
                report.changed += 1
            }
            try await client.confirm(change)
        }

        let today = calendar.startOfDay(for: Date())
        let pending = try await client.pendingSessions()
        let delivered = try await client.deliveredSessions(from: today)
        let isPending = Set(pending.map(\.id))
        let onWatch = Set(await scheduler.scheduledWorkouts.map(\.plan.id))

        // Soonest first, so that on a full watch it is the far ones that wait.
        for session in (pending + delivered).sorted(by: { $0.scheduledDate < $1.scheduledDate })
        where session.scheduledDate >= today {
            if !onWatch.contains(session.id) {
                guard await put(session) else { report.waitingForRoom += 1; continue }
                report.added += 1
            }
            if isPending.contains(session.id) { try await client.confirmDelivery(ofSession: session.id) }
        }

        try await client.reportWatchInventory(await scheduler.scheduledWorkouts.compactMap {
            WatchInventoryItem(id: $0.plan.id, displayName: $0.plan.workout.name, date: $0.date, complete: $0.complete)
        })
        return report
    }

    /// Takes everything of this app off the watch. For signing out. The
    /// sessions come back when the athlete signs in again.
    public func removeAll() async {
        await scheduler.removeAllWorkouts()
        state = State()
        file.delete()
    }

    // MARK: - One session

    /// Puts a session on the watch, in place of an earlier version of it.
    /// False when there is no room.
    private func put(_ session: SessionComposition) async -> Bool {
        await takeOff(session.id)
        let onWatch = await scheduler.scheduledWorkouts
        // WorkoutKit doesn't refuse one too many: it throws out nearly the
        // whole schedule. (Seen on iOS 26.5.)
        if onWatch.count >= WorkoutScheduler.maxAllowedScheduledWorkoutCount {
            let day = calendar.startOfDay(for: session.scheduledDate)
            let placed = onWatch.compactMap { item in
                calendar.date(from: item.date).map {
                    SessionPlacement.OnWatch(id: item.plan.id, day: $0, isComplete: item.complete)
                }
            }
            guard let leaving = SessionPlacement.sessionToRemove(
                for: day, from: placed, now: Date(), calendar: calendar
            ) else { return false }
            await takeOff(leaving)
            guard await scheduler.scheduledWorkouts.count < WorkoutScheduler.maxAllowedScheduledWorkoutCount
            else { return false }
        }
        let date = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: session.scheduledDate)
        await scheduler.schedule(SessionBuilder.plan(for: session), at: date)
        state.dates[session.id] = date
        try? file.save(state)
        return true
    }

    /// Whether it was there.
    @discardableResult
    private func takeOff(_ id: UUID) async -> Bool {
        guard let item = await scheduler.scheduledWorkouts.first(where: { $0.plan.id == id }) else { return false }
        await scheduler.remove(item.plan, at: state.dates[id] ?? item.date)
        state.dates[id] = nil
        try? file.save(state)
        return true
    }

    // MARK: - Matching

    /// The planned session a workout was started from: the watch keeps the
    /// plan with the workout. Hand it to `HealthSync`:
    ///
    ///     HealthSync(client: client, account: account.id, matcher: watch.matcher)
    ///
    /// A run recorded any other way has no session. The athlete can link it
    /// in the dashboard.
    public nonisolated var matcher: @Sendable (HKWorkout) async -> UUID? {
        { [client] workout in
            // Throws for a workout without a plan, which is the usual case.
            guard let plan = try? await workout.workoutPlan else { return nil }
            // Another app's plan has an id the server doesn't know.
            struct Item: Decodable, Sendable { let id: UUID }
            for page in 0..<5 {
                let items: [Item]? = try? await client.value(.get, "api/queue", query: [
                    "limit": "200", "offset": String(page * 200),
                ])
                guard let items else { return nil }
                if items.contains(where: { $0.id == plan.id }) { return plan.id }
                if items.count < 200 { return nil }
            }
            return nil
        }
    }
}

extension WorkoutPlan.Workout {
    var name: String {
        if case .custom(let workout) = self { workout.displayName ?? "Workout" } else { "Workout" }
    }
}
#endif

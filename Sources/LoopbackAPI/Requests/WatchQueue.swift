import Foundation

/// A session to do on the watch: a warmup, blocks of steps, a cooldown.
/// `LoopbackWorkouts` turns it into one the Workout app runs.
public struct SessionComposition: Codable, Hashable, Sendable, Identifiable {
    public struct Goal: Codable, Hashable, Sendable {
        /// "open", "distance", "time" or "energy".
        public let type: String
        public let value: Double?
        /// "meters", "kilometers", "miles", "seconds", "minutes", "kilocalories".
        public let unit: String?

        public init(type: String, value: Double? = nil, unit: String? = nil) {
            self.type = type
            self.value = value
            self.unit = unit
        }
    }

    /// When the watch should speak up.
    public struct Alert: Codable, Hashable, Sendable {
        /// "speed", "heartRate", "heartRateZone", "cadence", "power", "powerZone".
        public let type: String
        public let min: Double?
        public let max: Double?
        public let zone: Int?
        /// "metersPerSecond" or "kilometersPerHour", for a speed.
        public let unit: String?

        public init(type: String, min: Double? = nil, max: Double? = nil, zone: Int? = nil, unit: String? = nil) {
            self.type = type
            self.min = min
            self.max = max
            self.zone = zone
            self.unit = unit
        }
    }

    public struct Step: Codable, Hashable, Sendable {
        /// "work" or "recovery"; nil for a warmup and a cooldown.
        public let purpose: String?
        public let goal: Goal
        public let alert: Alert?

        public init(purpose: String? = nil, goal: Goal, alert: Alert? = nil) {
            self.purpose = purpose
            self.goal = goal
            self.alert = alert
        }
    }

    public struct Block: Codable, Hashable, Sendable {
        public let iterations: Int
        public let steps: [Step]

        public init(iterations: Int = 1, steps: [Step]) {
            self.iterations = iterations
            self.steps = steps
        }
    }

    public let id: UUID
    public let displayName: String
    /// "running", "cycling", "walking", "hiking" or "swimming".
    public let activityType: String
    /// "outdoor" or "indoor".
    public let location: String
    public let scheduledDate: Date
    public let warmup: Step?
    public let blocks: [Block]
    public let cooldown: Step?

    public init(
        id: UUID = UUID(), displayName: String, activityType: String = "running", location: String = "outdoor",
        scheduledDate: Date, warmup: Step? = nil, blocks: [Block], cooldown: Step? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.activityType = activityType
        self.location = location
        self.scheduledDate = scheduledDate
        self.warmup = warmup
        self.blocks = blocks
        self.cooldown = cooldown
    }
}

public enum SessionStatus: String, Codable, Sendable {
    /// Waiting for a phone to put it on the watch.
    case pending
    case fetched
    /// On the watch.
    case synced
    case completed
    case skipped
}

/// A change the coach made to a session that is on the watch already.
public struct SessionChange: Decodable, Sendable, Identifiable {
    /// The id to confirm the change with.
    public let id: UUID
    /// The session to change.
    public let workoutId: UUID
    /// "edit" or "delete".
    public let action: String
    /// What an edited session becomes.
    public let composition: SessionComposition?
}

/// A session on the watch, reported so the coach knows what is there.
public struct WatchInventoryItem: Encodable, Hashable, Sendable {
    public struct Moment: Encodable, Hashable, Sendable {
        public let year: Int
        public let month: Int
        public let day: Int
        public let hour: Int
        public let minute: Int
    }

    public let id: UUID
    public let displayName: String
    public let date: Moment
    public let complete: Bool

    /// Nil without at least a day.
    public init?(id: UUID, displayName: String, date: DateComponents, complete: Bool) {
        guard let year = date.year, let month = date.month, let day = date.day else { return nil }
        self.id = id
        self.displayName = displayName
        self.date = Moment(year: year, month: month, day: day, hour: date.hour ?? 0, minute: date.minute ?? 0)
        self.complete = complete
    }
}

// `WatchSchedule` in LoopbackWorkouts makes these requests in the right order.
extension LoopbackClient {
    /// Sessions no phone has put on the watch yet.
    public func pendingSessions() async throws -> [SessionComposition] {
        try await list("api/workouts/queue")
    }

    /// Sessions that were put on the watch and are still to come. A new
    /// phone starts with an empty watch schedule and gets them back from here.
    public func deliveredSessions(from: Date) async throws -> [SessionComposition] {
        try await list("api/workouts/queue/scheduled", query: ["from": LoopbackJSON.string(from: from)])
    }

    /// Tells the server a pending session is on the watch.
    public func confirmDelivery(ofSession id: UUID) async throws {
        try await send(.delete, "api/workouts/queue/\(id.uuidString)", accepting: [404])
    }

    public func setStatus(_ status: SessionStatus, ofSession id: UUID) async throws {
        try await send(.patch, "api/queue/\(id.uuidString)/status", body: encode(["status": status.rawValue]))
    }

    /// Plans a session. A phone with Loopback, or an app that uses
    /// `WatchSchedule`, puts it on the watch.
    @discardableResult
    public func planSession(
        _ session: SessionComposition, description: String? = nil, plan: UUID? = nil
    ) async throws -> PlannedSession {
        struct Body: Encodable {
            let activityType, title: String
            let description: String?
            let workoutData: SessionComposition
            let planId: UUID?
            let scheduledDate: Date
        }
        return try await value(.post, "api/queue", body: encode(Body(
            activityType: session.activityType, title: session.displayName, description: description,
            workoutData: session, planId: plan, scheduledDate: session.scheduledDate
        )))
    }

    /// Changes from the coach that are not on the watch yet.
    public func sessionChanges() async throws -> [SessionChange] {
        try await list("api/workouts/actions")
    }

    /// Tells the server a change is on the watch.
    public func confirm(_ change: SessionChange) async throws {
        try await send(.delete, "api/workouts/actions/\(change.id.uuidString)", accepting: [404])
    }

    /// Replaces what the server believes is on the watch.
    public func reportWatchInventory(_ items: [WatchInventoryItem]) async throws {
        try await send(.put, "api/workouts/inventory", body: encode(items))
    }
}

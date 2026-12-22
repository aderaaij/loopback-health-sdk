import Foundation

/// A value at a moment, in the unit its series is in.
public struct Sample: Codable, Hashable, Sendable {
    public let timestamp: Date
    public let value: Double

    public init(timestamp: Date, value: Double) {
        self.timestamp = timestamp
        self.value = value
    }
}

public struct RoutePoint: Codable, Hashable, Sendable {
    public let timestamp: Date
    public let latitude: Double
    public let longitude: Double
    /// Metres.
    public let altitude: Double
    /// Metres per second.
    public let speed: Double
    public let course: Double
    public let horizontalAccuracy: Double
    public let verticalAccuracy: Double

    public init(
        timestamp: Date, latitude: Double, longitude: Double, altitude: Double, speed: Double = -1,
        course: Double = -1, horizontalAccuracy: Double = 0, verticalAccuracy: Double = 0
    ) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.speed = speed
        self.course = course
        self.horizontalAccuracy = horizontalAccuracy
        self.verticalAccuracy = verticalAccuracy
    }
}

/// One kilometre, or what was left at the end.
public struct Split: Codable, Hashable, Sendable {
    public let index: Int
    /// Metres.
    public let distance: Double
    /// Seconds, pauses left out.
    public let duration: Double
    /// Seconds per kilometre.
    public let pace: Double
    public let averageHeartRate: Double?
    public let averageCadence: Double?
    public let averagePower: Double?
    public let elevationGain: Double?
    public let elevationLoss: Double?
    public let startDate: Date
    public let endDate: Date

    public init(
        index: Int, distance: Double, duration: Double, pace: Double, averageHeartRate: Double? = nil,
        averageCadence: Double? = nil, averagePower: Double? = nil, elevationGain: Double? = nil,
        elevationLoss: Double? = nil, startDate: Date, endDate: Date
    ) {
        self.index = index
        self.distance = distance
        self.duration = duration
        self.pace = pace
        self.averageHeartRate = averageHeartRate
        self.averageCadence = averageCadence
        self.averagePower = averagePower
        self.elevationGain = elevationGain
        self.elevationLoss = elevationLoss
        self.startDate = startDate
        self.endDate = endDate
    }
}

public struct WorkoutEvent: Codable, Hashable, Sendable {
    /// "pause", "resume", "lap", "segment", "marker", "motionPaused",
    /// "motionResumed" or "pauseOrResumeRequest".
    public let type: String
    public let startDate: Date
    public let endDate: Date
    public let metadata: [String: String]?

    public init(type: String, startDate: Date, endDate: Date, metadata: [String: String]? = nil) {
        self.type = type
        self.startDate = startDate
        self.endDate = endDate
        self.metadata = metadata
    }
}

/// A part of a workout: one step of an interval session, one sport of several.
public struct WorkoutSegment: Codable, Hashable, Sendable {
    public let activityType: String
    public let startDate: Date
    public let endDate: Date
    public let duration: Double
    public let totalDistance: Double?
    public let totalEnergyBurned: Double?
    public let averageHeartRate: Double?
    public let events: [WorkoutEvent]?
    public let metadata: [String: String]?

    public init(
        activityType: String, startDate: Date, endDate: Date, duration: Double, totalDistance: Double? = nil,
        totalEnergyBurned: Double? = nil, averageHeartRate: Double? = nil, events: [WorkoutEvent]? = nil,
        metadata: [String: String]? = nil
    ) {
        self.activityType = activityType
        self.startDate = startDate
        self.endDate = endDate
        self.duration = duration
        self.totalDistance = totalDistance
        self.totalEnergyBurned = totalEnergyBurned
        self.averageHeartRate = averageHeartRate
        self.events = events
        self.metadata = metadata
    }
}

/// What was measured during a workout. Every part is optional.
public struct WorkoutSamples: Codable, Hashable, Sendable {
    public var route: [RoutePoint]?
    /// Beats per minute.
    public var heartRate: [Sample]?
    /// Steps per minute.
    public var cadence: [Sample]?
    /// Watts.
    public var power: [Sample]?
    /// Metres per second.
    public var speed: [Sample]?
    /// Metres.
    public var strideLength: [Sample]?
    /// Centimetres.
    public var verticalOscillation: [Sample]?
    /// Milliseconds.
    public var groundContactTime: [Sample]?
    public var splits: [Split]?
    public var activities: [WorkoutSegment]?
    public var events: [WorkoutEvent]?
    public var metadata: [String: String]?

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case route, heartRate, cadence, power, speed, strideLength, verticalOscillation, groundContactTime
        case splits, activities, events, metadata
    }

    /// Each part is read on its own: other clients write here too, and a part
    /// in another shape costs that part.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func part<T: Decodable>(_ key: CodingKeys) -> T? { try? c.decodeIfPresent(T.self, forKey: key) }
        route = part(.route)
        heartRate = part(.heartRate)
        cadence = part(.cadence)
        power = part(.power)
        speed = part(.speed)
        strideLength = part(.strideLength)
        verticalOscillation = part(.verticalOscillation)
        groundContactTime = part(.groundContactTime)
        splits = part(.splits)
        activities = part(.activities)
        events = part(.events)
        metadata = part(.metadata)
    }
}

/// A workout to send to the server.
public struct WorkoutUpload: Encodable, Sendable {
    /// The workout's id in Health. Sending the same id again replaces it.
    public var id: UUID
    /// "running", "cycling", "traditionalStrength" and so on.
    public var activityType: String
    public var startDate: Date
    public var endDate: Date
    /// Seconds, pauses left out.
    public var duration: Double
    /// Metres.
    public var totalDistance: Double?
    /// Kilocalories.
    public var totalEnergyBurned: Double?
    /// The bundle identifier of the app that recorded it.
    public var source: String?
    /// The planned session the workout was. Sending nil for a workout the
    /// server has already takes away a link that was made automatically.
    public var planWorkoutId: UUID?
    /// How hard it felt, 1 to 10.
    public var effortScore: Double?
    public var estimatedEffortScore: Double?
    public var endHeartRate: Double?
    public var heartRateAfter1Min: Double?
    public var heartRateAfter2Min: Double?
    /// Belongs to the body domain: leave it out when that is not shared.
    public var vo2Max: Double?
    /// The time zone it was recorded in, as "Europe/Lisbon".
    public var timeZone: String?
    public var samples = WorkoutSamples()

    public init(id: UUID, activityType: String, startDate: Date, endDate: Date, duration: Double) {
        self.id = id
        self.activityType = activityType
        self.startDate = startDate
        self.endDate = endDate
        self.duration = duration
    }

    private enum CodingKeys: String, CodingKey {
        case id, activityType, startDate, endDate, duration, totalDistance, totalEnergyBurned, source
        case planWorkoutId, effortScore, estimatedEffortScore, endHeartRate, heartRateAfter1Min
        case heartRateAfter2Min, vo2Max, timeZone, samples = "data"
    }
}

/// A workout as the server keeps it, without what was measured during it.
public struct Workout: Decodable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let activityType: String
    public let startDate: Date
    public let endDate: Date
    public let duration: Double?
    public let totalDistance: Double?
    public let totalEnergyBurned: Double?
    public let source: String?
    public let timeZone: String?
    /// The day it was done on, where the athlete was.
    public let localDate: CalendarDay?
    /// The planned session it counts for.
    public let planWorkoutId: UUID?
    /// The athlete made or removed that link by hand; uploads leave it alone.
    public let planLinkManual: Bool?
    public let effortScore: Double?
    public let estimatedEffortScore: Double?
    public let vo2Max: Double?
    /// The coach wrote about it: see `LoopbackClient.workoutContext`.
    public let hasAnalysis: Bool?
}

/// The planned session behind a workout, and what the coach made of it.
public struct WorkoutContext: Decodable, Sendable {
    public struct Analysis: Decodable, Sendable {
        public let headline: String?
        /// Plain text or light Markdown.
        public let summary: String
    }

    public struct Plan: Decodable, Sendable, Identifiable {
        public let id: UUID
        public let name: String
    }

    public let workoutId: UUID
    public let planWorkoutId: UUID?
    public let queueItem: PlannedSession?
    public let plan: Plan?
    public let analysis: Analysis?
}

/// The workouts of one kind in one week, month or year.
public struct WorkoutSummary: Decodable, Hashable, Sendable {
    /// Starts with the period's first day; see `firstDay`.
    public let period: String
    public let activityType: String?
    public let count: Int
    public let totalDistance: Double?
    public let totalDuration: Double?
    public let totalEnergyBurned: Double?

    public var firstDay: CalendarDay? { CalendarDay(String(period.prefix(10))) }
}

extension LoopbackClient {
    /// Saves a workout, or replaces the one with the same id. Returns it as
    /// the server has it, with the planned session it now counts for.
    @discardableResult
    public func upload(_ workout: WorkoutUpload) async throws -> Workout {
        try await value(.post, "api/workouts", body: encode(workout), repeatable: true)
    }

    /// Newest first, at most 200 at a time.
    public func workouts(
        activityType: String? = nil, from: Date? = nil, to: Date? = nil, limit: Int = 50, offset: Int = 0
    ) async throws -> [Workout] {
        var query = ["limit": String(min(max(limit, 1), 200)), "offset": String(max(offset, 0))]
        query["activity_type"] = activityType
        query["start_after"] = from.map(LoopbackJSON.string)
        query["start_before"] = to.map(LoopbackJSON.string)
        return try await list("api/workouts", query: query)
    }

    public func workout(id: UUID) async throws -> Workout {
        try await value(.get, "api/workouts/\(id.uuidString)")
    }

    /// What was measured during a workout: heart rate, route, splits.
    public func samples(ofWorkout id: UUID) async throws -> WorkoutSamples {
        struct Full: Decodable, Sendable { let data: WorkoutSamples }
        return try await value(.get, "api/workouts/\(id.uuidString)", as: Full.self).data
    }

    public func workoutContext(id: UUID) async throws -> WorkoutContext {
        try await value(.get, "api/workouts/\(id.uuidString)/context")
    }

    /// Counts a workout for a planned session, or for none. This is the
    /// athlete's own choice, and later uploads keep it.
    public func linkWorkout(_ id: UUID, toSession session: UUID?) async throws {
        let body = JSONValue.object(["planWorkoutId": session.map { .string($0.uuidString) } ?? .null])
        try await send(.put, "api/workouts/\(id.uuidString)/plan-link", body: encode(body))
    }

    /// Removes a workout from the server. It stays in Health.
    public func deleteWorkout(id: UUID) async throws {
        try await send(.delete, "api/workouts/\(id.uuidString)", accepting: [404])
    }

    public enum SummaryPeriod: String, Sendable { case week, month, year }

    /// Totals per period and activity, newest first. Periods without a
    /// workout are left out.
    public func workoutSummary(by period: SummaryPeriod, activityType: String? = nil) async throws -> [WorkoutSummary] {
        var query = ["period": period.rawValue]
        query["activity_type"] = activityType
        return try await list("api/workouts/summary", query: query)
    }
}

import Foundation

/// A day of health figures. Leave out what was not measured: the server never
/// overwrites a stored figure with nothing. A figure that is there has to be
/// for the whole day, because it replaces the one stored.
public struct DailyMetrics: Codable, Hashable, Sendable {
    public var date: CalendarDay
    /// Beats per minute.
    public var restingHeartRate: Double?
    /// Milliseconds.
    public var hrvSdnn: Double?
    /// Breaths per minute.
    public var respiratoryRate: Double?
    /// Percent, 0 to 100.
    public var spo2: Double?
    /// Degrees Celsius, on the day the athlete woke up.
    public var wristTemperature: Double?
    /// Kilograms.
    public var weight: Double?
    /// Percent, 0 to 100.
    public var bodyFatPercentage: Double?
    /// Kilograms.
    public var leanBodyMass: Double?
    /// mL/kg/min.
    public var vo2Max: Double?
    public var steps: Int?
    /// Kilocalories, workouts included.
    public var activeEnergyBurned: Double?
    /// Kilocalories burned at rest.
    public var basalEnergyBurned: Double?
    /// Hours slept. The server works it out from the sleep samples; it is
    /// here to read, and ignored for an account that sends those.
    public private(set) var sleepDuration: Double?

    public init(date: CalendarDay) {
        self.date = date
    }

    /// There is a figure for the day.
    public var hasValues: Bool {
        restingHeartRate != nil || hrvSdnn != nil || respiratoryRate != nil || spo2 != nil
            || wristTemperature != nil || weight != nil || bodyFatPercentage != nil || leanBodyMass != nil
            || vo2Max != nil || steps != nil || activeEnergyBurned != nil || basalEnergyBurned != nil
    }
}

public enum SleepStage: String, Codable, Sendable {
    case rem, core, deep, awake, unspecified
    case inBed = "in_bed"
}

/// A stretch of sleep as a watch or an app recorded it. The server merges
/// overlapping ones and decides which night they belong to.
public struct SleepSample: Codable, Hashable, Sendable {
    public let start: Date
    public let end: Date
    public let stage: SleepStage
    /// The bundle identifier of the app that wrote it.
    public let source: String

    /// Nil for a sample shorter than a second. Times are sent in whole
    /// seconds, and the server refuses a whole request over one sample that
    /// ends when it starts.
    public init?(start: Date, end: Date, stage: SleepStage, source: String) {
        let first = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))
        let last = Date(timeIntervalSince1970: end.timeIntervalSince1970.rounded(.down))
        guard last > first else { return nil }
        self.start = first
        self.end = last
        self.stage = stage
        self.source = source
    }
}

/// A day of food and drink. As with `DailyMetrics`, a total is for the whole
/// day or it is left out.
public struct DailyNutrition: Codable, Hashable, Sendable {
    public var date: CalendarDay
    public var energyKcal: Double?
    public var carbsG: Double?
    public var proteinG: Double?
    public var fatG: Double?
    public var saturatedFatG: Double?
    public var fiberG: Double?
    public var sugarG: Double?
    public var sodiumMg: Double?
    public var potassiumMg: Double?
    public var cholesterolMg: Double?
    public var waterMl: Double?
    public var caffeineMg: Double?
    /// Keys as "iron_mg".
    public var micros: [String: Double]?
    /// How many things were logged.
    public var entryCount: Int?
    /// The names of the apps they were logged in.
    public var sources: [String]?
    /// The day is not over yet, so the totals will grow. The server leaves
    /// such a day out of its averages.
    public var partial: Bool?

    public init(date: CalendarDay) {
        self.date = date
    }
}

extension LoopbackClient {
    private struct Upserted: Decodable, Sendable { let upserted: Int }

    /// Saves days of health figures, added to what the server has.
    public func upload(_ days: [DailyMetrics]) async throws {
        struct Body: Encodable { let metrics: [DailyMetrics] }
        for chunk in days.chunks(of: 400) {
            let _: Upserted = try await value(
                .post, "api/health/metrics", body: encode(Body(metrics: chunk)), repeatable: true
            )
        }
    }

    /// Newest first. Days without a figure are left out.
    public func dailyMetrics(from: CalendarDay, to: CalendarDay? = nil) async throws -> [DailyMetrics] {
        try await list("api/health/metrics", query: Self.range(from, to))
    }

    /// Saves sleep. The server keeps each sample once, so sending a night
    /// again is fine. Returns how many were new.
    @discardableResult
    public func upload(_ samples: [SleepSample], timeZone: TimeZone = .current) async throws -> Int {
        struct Body: Encodable { let timezone: String; let samples: [SleepSample] }
        struct Stored: Decodable, Sendable { let stored: Int }
        var stored = 0
        for chunk in samples.chunks(of: 2000) {
            let answer: Stored = try await value(
                .post, "api/health/sleep/samples",
                body: encode(Body(timezone: timeZone.identifier, samples: chunk)), repeatable: true
            )
            stored += answer.stored
        }
        return stored
    }

    /// Saves days of food and drink, added to what the server has.
    public func upload(_ days: [DailyNutrition]) async throws {
        struct Body: Encodable { let days: [DailyNutrition] }
        for chunk in days.chunks(of: 400) {
            let _: Upserted = try await value(
                .post, "api/nutrition", body: encode(Body(days: chunk)), repeatable: true
            )
        }
    }

    /// Newest first. A day that is not there was not logged, which is not
    /// the same as nothing eaten.
    public func nutrition(from: CalendarDay, to: CalendarDay? = nil) async throws -> [DailyNutrition] {
        try await list("api/nutrition", query: Self.range(from, to))
    }

    private static func range(_ from: CalendarDay, _ to: CalendarDay?) -> [String: String] {
        var query = ["start_date": from.description]
        query["end_date"] = to?.description
        return query
    }
}

extension Array {
    func chunks(of size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}

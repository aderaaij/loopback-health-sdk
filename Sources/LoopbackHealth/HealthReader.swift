#if os(iOS)
import CoreLocation
import HealthKit
import LoopbackAPI

/// Reads Apple Health in the shapes the server takes. Sends nothing: use it
/// on its own to show an athlete their data, or let `HealthSync` do both.
///
/// Health never tells an app that reading was refused. It looks the same as
/// having no data, so don't tell an athlete either one as a fact.
public struct HealthReader: Sendable {
    let store: HKHealthStore
    let calendar: Calendar

    public init(store: HKHealthStore = HKHealthStore(), calendar: Calendar = .current) {
        self.store = store
        self.calendar = calendar
    }

    // MARK: - Workouts

    /// Workouts since a date, newest first, one of each when two apps
    /// recorded the same.
    public func workouts(since start: Date) async throws -> [HKWorkout] {
        let found = try await reading {
            try await HKSampleQueryDescriptor(
                predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: nil, options: .strictStartDate))],
                sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)]
            ).result(for: store)
        } ?? []
        let kept = WorkoutMath.withoutDuplicates(found.map {
            .init(id: $0.uuid, start: $0.startDate, end: $0.endDate, isSpecific: $0.workoutActivityType != .other)
        })
        let byId = Dictionary(found.map { ($0.uuid, $0) }) { first, _ in first }
        return kept.compactMap { byId[$0.id] }
    }

    /// Everything Health has about one workout, ready to send. Long series
    /// are thinned out; splits and averages come from the full ones.
    ///
    /// - Parameter includesVO2Max: the estimate belongs to the body domain,
    ///   so only when the athlete shares that.
    public func details(of workout: HKWorkout, includesVO2Max: Bool) async throws -> WorkoutUpload {
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        async let route = route(of: workout)
        async let heartRate = series(.heartRate, perMinute, of: workout)
        async let cadence = cadence(of: workout)
        async let power = series(.runningPower, .watt(), of: workout)
        async let speed = series(.runningSpeed, HKUnit.meter().unitDivided(by: .second()), of: workout)
        async let stride = series(.runningStrideLength, .meter(), of: workout)
        async let oscillation = series(.runningVerticalOscillation, .meterUnit(with: .centi), of: workout)
        async let contact = series(.runningGroundContactTime, .secondUnit(with: .milli), of: workout)
        async let felt = effort(.workoutEffortScore, of: workout)
        async let estimated = effort(.estimatedWorkoutEffortScore, of: workout)
        // Measured after the workout, and not part of it in Health.
        async let around = samples(.heartRate, perMinute, matching: HKQuery.predicateForSamples(
            withStart: workout.endDate.addingTimeInterval(-30), end: workout.endDate.addingTimeInterval(150)
        ))
        async let vo2Max = includesVO2Max ? vo2Max(for: workout) : nil

        let events = (workout.workoutEvents ?? []).map(WorkoutEvent.init)
        let pauses = WorkoutMath.pauses(in: events, workoutEnd: workout.endDate)
        let recovery = WorkoutMath.recovery(samples: try await around, workoutEnd: workout.endDate, pauses: pauses)

        var upload = WorkoutUpload(
            id: workout.uuid, activityType: workout.workoutActivityType.loopbackName,
            startDate: workout.startDate, endDate: workout.endDate, duration: workout.duration
        )
        upload.totalDistance = workout.statistics(for: HKQuantityType(workout.workoutActivityType.distanceType))?
            .sumQuantity()?.doubleValue(for: .meter())
        upload.totalEnergyBurned = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?.doubleValue(for: .kilocalorie())
        upload.source = workout.sourceRevision.source.bundleIdentifier
        upload.timeZone = workout.metadata?[HKMetadataKeyTimeZone] as? String
        upload.effortScore = try await felt
        upload.estimatedEffortScore = try await estimated
        upload.endHeartRate = recovery?.atEnd
        upload.heartRateAfter1Min = recovery?.afterOneMinute
        upload.heartRateAfter2Min = recovery?.afterTwoMinutes
        upload.vo2Max = try await vo2Max

        func kept<T>(_ items: [T], _ limit: Int = 1800) -> [T]? {
            items.isEmpty ? nil : WorkoutMath.thinned(items, to: limit)
        }
        upload.samples.splits = WorkoutMath.splits(
            route: try await route, heartRate: try await heartRate, cadence: try await cadence,
            power: try await power, pauses: pauses
        )
        upload.samples.route = kept(try await route, 2000)
        upload.samples.heartRate = kept(try await heartRate)
        upload.samples.cadence = kept(try await cadence)
        upload.samples.power = kept(try await power)
        upload.samples.speed = kept(try await speed)
        upload.samples.strideLength = kept(try await stride)
        upload.samples.verticalOscillation = kept(try await oscillation)
        upload.samples.groundContactTime = kept(try await contact)
        upload.samples.events = events.isEmpty ? nil : events
        let segments = workout.workoutActivities.compactMap(WorkoutSegment.init)
        upload.samples.activities = segments.isEmpty ? nil : segments
        upload.samples.metadata = workout.metadata.map(texts)
        return upload
    }

    private func route(of workout: HKWorkout) async throws -> [RoutePoint] {
        try await reading {
            let routes = try await HKSampleQueryDescriptor(
                predicates: [.workoutRoute(HKQuery.predicateForObjects(from: workout))],
                sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store)
            guard let route = routes.first else { return [] }
            var points: [RoutePoint] = []
            for try await location in HKWorkoutRouteQueryDescriptor(route).results(for: store) {
                points.append(RoutePoint(
                    timestamp: location.timestamp, latitude: location.coordinate.latitude,
                    longitude: location.coordinate.longitude, altitude: location.altitude, speed: location.speed,
                    course: location.course, horizontalAccuracy: location.horizontalAccuracy,
                    verticalAccuracy: location.verticalAccuracy
                ))
            }
            return points
        } ?? []
    }

    private func series(
        _ type: HKQuantityTypeIdentifier, _ unit: HKUnit, of workout: HKWorkout
    ) async throws -> [Sample] {
        try await samples(type, unit, matching: HKQuery.predicateForObjects(from: workout))
    }

    /// Readings, oldest first. Health packs many into one sample, which are
    /// taken out again.
    private func samples(
        _ type: HKQuantityTypeIdentifier, _ unit: HKUnit, matching predicate: NSPredicate
    ) async throws -> [Sample] {
        try await reading {
            let type = HKQuantityType(type)
            var readings: [Sample] = []
            for sample in try await quantities(type, predicate) {
                if sample.count == 1 {
                    readings.append(Sample(timestamp: sample.startDate, value: sample.quantity.doubleValue(for: unit)))
                    continue
                }
                let packed = HKQuantitySeriesSampleQueryDescriptor(
                    predicate: .quantitySample(type: type, predicate: HKQuery.predicateForObject(with: sample.uuid)),
                    options: .orderByQuantitySampleStartDate
                )
                for try await entry in packed.results(for: store) {
                    readings.append(Sample(
                        timestamp: entry.dateInterval.start, value: entry.quantity.doubleValue(for: unit)
                    ))
                }
            }
            return readings.sorted { $0.timestamp < $1.timestamp }
        } ?? []
    }

    /// From the steps in the workout, so there only when the athlete shares
    /// daily activity, the domain steps belong to.
    private func cadence(of workout: HKWorkout) async throws -> [Sample] {
        try await reading {
            try await quantities(HKQuantityType(.stepCount), HKQuery.predicateForObjects(from: workout)).compactMap {
                let minutes = $0.endDate.timeIntervalSince($0.startDate) / 60
                guard minutes > 0 else { return nil }
                return Sample(timestamp: $0.startDate, value: $0.quantity.doubleValue(for: .count()) / minutes)
            }
        } ?? []
    }

    private func effort(_ type: HKQuantityTypeIdentifier, of workout: HKWorkout) async throws -> Double? {
        try await reading {
            let related = HKQuery.predicateForWorkoutEffortSamplesRelated(workout: workout, activity: nil)
            return try await quantities(HKQuantityType(type), related).last?.quantity.doubleValue(for: .appleEffortScore())
        } ?? nil
    }

    /// Health doesn't link the estimate to its workout: it is the last one
    /// from the start to a few minutes after the end.
    private func vo2Max(for workout: HKWorkout) async throws -> Double? {
        try await reading {
            let around = HKQuery.predicateForSamples(
                withStart: workout.startDate, end: workout.endDate.addingTimeInterval(300), options: .strictStartDate
            )
            return try await quantities(HKQuantityType(.vo2Max), around).last?.quantity.doubleValue(for: .vo2Max)
        } ?? nil
    }

    // MARK: - Days

    /// Health figures per day, oldest first, for the domains given. Days
    /// without any are left out. Sleep is apart, in `sleep(from:to:)`.
    ///
    /// - Parameter start: moved back to the start of its day, because a
    ///   total over part of a day is no total.
    public func dailyMetrics(from start: Date, to end: Date, domains: Set<DataDomain>) async throws -> [DailyMetrics] {
        typealias Figures = [Date: Double]
        let start = calendar.startOfDay(for: start)
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let kilo = HKUnit.gramUnit(with: .kilo)
        let (recovery, body, activity) =
            (domains.contains(.recovery), domains.contains(.body), domains.contains(.activity))

        // A domain that isn't shared is not read at all.
        func totals(_ wanted: Bool, _ type: HKQuantityTypeIdentifier, _ unit: HKUnit) async throws -> Figures {
            wanted ? try await perDay(type, unit, .cumulativeSum, from: start, to: end) : [:]
        }
        func averages(_ wanted: Bool, _ type: HKQuantityTypeIdentifier, _ unit: HKUnit) async throws -> Figures {
            wanted ? try await perDay(type, unit, .discreteAverage, from: start, to: end) : [:]
        }
        func latest(_ wanted: Bool, _ type: HKQuantityTypeIdentifier, _ unit: HKUnit) async throws -> Figures {
            wanted ? try await lastPerDay(type, unit, from: start, to: end) : [:]
        }

        async let restingHeartRate = averages(recovery, .restingHeartRate, perMinute)
        async let hrv = averages(recovery, .heartRateVariabilitySDNN, .secondUnit(with: .milli))
        async let respiratoryRate = averages(recovery, .respiratoryRate, perMinute)
        async let spo2 = averages(recovery, .oxygenSaturation, .percent())
        async let wristTemperature = recovery ? wristTemperatures(from: start, to: end) : [:]
        async let weight = latest(body, .bodyMass, kilo)
        async let bodyFat = latest(body, .bodyFatPercentage, .percent())
        async let leanMass = latest(body, .leanBodyMass, kilo)
        async let vo2Max = averages(body, .vo2Max, .vo2Max)
        async let steps = totals(activity, .stepCount, .count())
        async let active = totals(activity, .activeEnergyBurned, .kilocalorie())
        async let basal = totals(activity, .basalEnergyBurned, .kilocalorie())

        var days: [Date: DailyMetrics] = [:]
        func fill(_ figures: Figures, _ set: (inout DailyMetrics, Double) -> Void) {
            for (day, value) in figures {
                set(&days[day, default: DailyMetrics(date: CalendarDay(day, in: calendar.timeZone))], value)
            }
        }
        fill(try await restingHeartRate) { $0.restingHeartRate = $1 }
        fill(try await hrv) { $0.hrvSdnn = $1 }
        fill(try await respiratoryRate) { $0.respiratoryRate = $1 }
        fill(try await spo2) { $0.spo2 = $1 * 100 }
        fill(try await wristTemperature) { $0.wristTemperature = $1 }
        fill(try await weight) { $0.weight = $1 }
        fill(try await bodyFat) { $0.bodyFatPercentage = $1 * 100 }
        fill(try await leanMass) { $0.leanBodyMass = $1 }
        fill(try await vo2Max) { $0.vo2Max = $1 }
        fill(try await steps) { $0.steps = Int($1) }
        fill(try await active) { $0.activeEnergyBurned = $1 }
        fill(try await basal) { $0.basalEnergyBurned = $1 }
        return days.values.sorted { $0.date < $1.date }
    }

    /// Food and drink per day, oldest first. Days without any are left out,
    /// and today is marked as not over yet.
    public func nutrition(from start: Date, to end: Date, now: Date = Date()) async throws -> [DailyNutrition] {
        let start = calendar.startOfDay(for: start)
        var days: [Date: DailyNutrition] = [:]
        func day(_ date: Date) -> DailyNutrition {
            days[date] ?? DailyNutrition(date: CalendarDay(date, in: calendar.timeZone))
        }

        // Food apps write a meal's nutrients together, so energy stands for
        // the number of things logged.
        let during = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        let entries = try await reading { try await quantities(HKQuantityType(.dietaryEnergyConsumed), during) } ?? []
        let logged = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.startDate) }
        for (date, entries) in logged {
            var row = day(date)
            row.entryCount = entries.count
            row.sources = Set(entries.map(\.sourceRevision.source.name)).sorted()
            days[date] = row
        }

        for nutrient in Nutrient.totals + Nutrient.micros {
            let sums = try await perDay(nutrient.type, nutrient.unit, .cumulativeSum, from: start, to: end)
            guard !sums.isEmpty else { continue }
            switch nutrient.field {
            case .total(let set):
                for (date, sum) in sums {
                    var row = day(date)
                    set(&row, sum)
                    days[date] = row
                }
            case .micro(let key):
                let naming = try await reading { try await quantities(HKQuantityType(nutrient.type), during) } ?? []
                let counts = Dictionary(grouping: naming) { calendar.startOfDay(for: $0.startDate) }.mapValues(\.count)
                for (date, sum) in sums
                where NutritionRules.isCovered(entries: logged[date]?.count, naming: counts[date]) {
                    var row = day(date)
                    row.micros = (row.micros ?? [:]).merging([key: sum]) { $1 }
                    days[date] = row
                }
            }
        }

        let today = calendar.startOfDay(for: now)
        return days.map { date, row in
            var row = row
            row.partial = date == today
            return row
        }.sorted { $0.date < $1.date }
    }

    /// Per day, keyed by the day's first moment.
    private func perDay(
        _ type: HKQuantityTypeIdentifier, _ unit: HKUnit, _ options: HKStatisticsOptions, from start: Date, to end: Date
    ) async throws -> [Date: Double] {
        try await reading {
            let days = try await HKStatisticsCollectionQueryDescriptor(
                predicate: .quantitySample(
                    type: HKQuantityType(type),
                    predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
                ),
                options: options, anchorDate: start, intervalComponents: DateComponents(day: 1)
            ).result(for: store)
            var values: [Date: Double] = [:]
            days.enumerateStatistics(from: start, to: end) { day, _ in
                let figure = options == .cumulativeSum ? day.sumQuantity() : day.averageQuantity()
                if let figure { values[calendar.startOfDay(for: day.startDate)] = figure.doubleValue(for: unit) }
            }
            return values
        } ?? [:]
    }

    private func lastPerDay(
        _ type: HKQuantityTypeIdentifier, _ unit: HKUnit, from start: Date, to end: Date
    ) async throws -> [Date: Double] {
        try await reading {
            let during = HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
            return Dictionary(try await quantities(HKQuantityType(type), during).map {
                (calendar.startOfDay(for: $0.startDate), $0.quantity.doubleValue(for: unit))
            }) { $1 }
        } ?? [:]
    }

    /// One a night, on the day the athlete woke up: the reading starts the
    /// evening before.
    private func wristTemperatures(from start: Date, to end: Date) async throws -> [Date: Double] {
        try await reading {
            let ending = NSPredicate(
                format: "%K >= %@ AND %K <= %@",
                HKPredicateKeyPathEndDate, start as NSDate, HKPredicateKeyPathEndDate, end as NSDate
            )
            return Dictionary(try await quantities(HKQuantityType(.appleSleepingWristTemperature), ending).map {
                (calendar.startOfDay(for: $0.endDate), $0.quantity.doubleValue(for: .degreeCelsius()))
            }) { $1 }
        } ?? [:]
    }

    // MARK: - Sleep

    /// Sleep as it was recorded, overlaps and all. The server sorts out the
    /// nights.
    public func sleep(from start: Date, to end: Date) async throws -> [SleepSample] {
        try await reading {
            try await HKSampleQueryDescriptor(
                predicates: [.categorySample(
                    type: HKCategoryType(.sleepAnalysis),
                    predicate: HKQuery.predicateForSamples(withStart: start, end: end)
                )],
                sortDescriptors: [SortDescriptor(\.startDate)]
            ).result(for: store).compactMap(SleepSample.init)
        } ?? []
    }

    /// Sleep that reached Health since `anchor`, whichever night it is from,
    /// and the anchor for next time.
    func newSleep(since anchor: Data?) async throws -> (samples: [SleepSample], anchor: Data?) {
        let last = anchor.flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0) }
        // Without one the log goes back to the beginning.
        let recent = last == nil
            ? HKQuery.predicateForSamples(withStart: calendar.date(byAdding: .day, value: -14, to: Date()), end: nil)
            : nil
        return try await reading {
            let result = try await HKAnchoredObjectQueryDescriptor(
                predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis), predicate: recent)], anchor: last
            ).result(for: store)
            let next = try NSKeyedArchiver.archivedData(withRootObject: result.newAnchor, requiringSecureCoding: true)
            return (result.addedSamples.compactMap(SleepSample.init), next)
        } ?? ([], anchor)
    }

    // MARK: - Asking

    private func quantities(_ type: HKQuantityType, _ predicate: NSPredicate) async throws -> [HKQuantitySample] {
        try await HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        ).result(for: store)
    }

    /// Nil when Health has nothing to say about a type: none of it, or never
    /// asked about. Any other error is thrown, a locked phone's above all. To
    /// take that for "no data" would store a run without its heart rate.
    private func reading<T>(_ query: () async throws -> T) async throws -> T? {
        do {
            return try await query()
        } catch let error as HKError where [
            .errorNoData, .errorAuthorizationNotDetermined, .errorAuthorizationDenied,
        ].contains(error.code) {
            return nil
        }
    }
}

// MARK: - Health's shapes in the server's

extension HKUnit {
    static var vo2Max: HKUnit { HKUnit(from: "ml/kg*min") }
}

private func texts(_ metadata: [String: Any]) -> [String: String] {
    metadata.mapValues { "\($0)" }
}

extension WorkoutEvent {
    init(_ event: HKWorkoutEvent) {
        let type = switch event.type {
        case .pause: "pause"
        case .resume: "resume"
        case .lap: "lap"
        case .segment: "segment"
        case .marker: "marker"
        case .motionPaused: "motionPaused"
        case .motionResumed: "motionResumed"
        case .pauseOrResumeRequest: "pauseOrResumeRequest"
        @unknown default: "unknown"
        }
        self.init(
            type: type, startDate: event.dateInterval.start, endDate: event.dateInterval.end,
            metadata: event.metadata.map(texts)
        )
    }
}

extension WorkoutSegment {
    init?(_ activity: HKWorkoutActivity) {
        guard let end = activity.endDate else { return nil }
        let kind = activity.workoutConfiguration.activityType
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        self.init(
            activityType: kind.loopbackName, startDate: activity.startDate, endDate: end, duration: activity.duration,
            totalDistance: activity.statistics(for: HKQuantityType(kind.distanceType))?
                .sumQuantity()?.doubleValue(for: .meter()),
            totalEnergyBurned: activity.statistics(for: HKQuantityType(.activeEnergyBurned))?
                .sumQuantity()?.doubleValue(for: .kilocalorie()),
            averageHeartRate: activity.statistics(for: HKQuantityType(.heartRate))?
                .averageQuantity()?.doubleValue(for: perMinute),
            events: activity.workoutEvents.isEmpty ? nil : activity.workoutEvents.map(WorkoutEvent.init),
            metadata: activity.metadata.map(texts)
        )
    }
}

extension SleepSample {
    init?(_ sample: HKCategorySample) {
        let stage: SleepStage
        switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
        case .asleepREM: stage = .rem
        case .asleepCore: stage = .core
        case .asleepDeep: stage = .deep
        case .awake: stage = .awake
        case .asleepUnspecified: stage = .unspecified
        case .inBed: stage = .inBed
        default: return nil
        }
        self.init(
            start: sample.startDate, end: sample.endDate, stage: stage,
            source: sample.sourceRevision.source.bundleIdentifier
        )
    }
}

extension HKWorkoutActivityType {
    /// Where Health keeps the distance of such a workout.
    var distanceType: HKQuantityTypeIdentifier {
        switch self {
        case .cycling: .distanceCycling
        case .swimming: .distanceSwimming
        case .downhillSkiing, .snowboarding: .distanceDownhillSnowSports
        case .crossCountrySkiing: .distanceCrossCountrySkiing
        case .rowing: .distanceRowing
        default: .distanceWalkingRunning
        }
    }

    /// The server's name for it. The dashboard and the coach go by these.
    public var loopbackName: String {
        switch self {
        case .running: "running"
        case .walking: "walking"
        case .cycling: "cycling"
        case .hiking: "hiking"
        case .swimming: "swimming"
        case .crossTraining: "crossTraining"
        case .functionalStrengthTraining: "functionalStrength"
        case .traditionalStrengthTraining: "traditionalStrength"
        case .yoga: "yoga"
        case .pilates: "pilates"
        case .elliptical: "elliptical"
        case .rowing: "rowing"
        case .stairClimbing: "stairClimbing"
        case .highIntensityIntervalTraining: "hiit"
        case .coreTraining: "coreTraining"
        case .flexibility: "flexibility"
        case .cooldown: "cooldown"
        case .mixedCardio: "mixedCardio"
        case .cardioDance: "cardioDance"
        case .socialDance: "socialDance"
        case .mindAndBody: "mindAndBody"
        case .play: "play"
        case .fitnessGaming: "fitnessGaming"
        case .downhillSkiing: "downhillSkiing"
        case .crossCountrySkiing: "crossCountrySkiing"
        case .snowboarding: "snowboarding"
        case .surfingSports: "surfing"
        case .tennis: "tennis"
        case .soccer: "soccer"
        case .basketball: "basketball"
        case .golf: "golf"
        case .boxing: "boxing"
        case .kickboxing: "kickboxing"
        case .martialArts: "martialArts"
        case .climbing: "climbing"
        case .jumpRope: "jumpRope"
        case .stairs: "stairs"
        case .wheelchairWalkPace: "wheelchairWalk"
        case .wheelchairRunPace: "wheelchairRun"
        case .other: "other"
        default: "other(\(rawValue))"
        }
    }
}
#endif

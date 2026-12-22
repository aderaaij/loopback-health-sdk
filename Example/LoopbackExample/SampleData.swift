#if DEBUG && targetEnvironment(simulator)
import CoreLocation
import HealthKit

/// Fills the simulator's empty Health app with a made-up run and a few days
/// of made-up figures. Not compiled for a real phone.
enum SampleData {
    static func add() async throws {
        let store = HKHealthStore()
        let quantities: [HKQuantityTypeIdentifier] = [
            .heartRate, .distanceWalkingRunning, .activeEnergyBurned, .stepCount, .bodyMass, .restingHeartRate,
            .dietaryEnergyConsumed, .dietaryIron,
        ]
        var types: Set<HKSampleType> = [.workoutType(), HKSeriesType.workoutRoute(), HKCategoryType(.sleepAnalysis)]
        types.formUnion(quantities.map { HKQuantityType($0) })
        try await store.requestAuthorization(toShare: types, read: [])

        try await addRun(to: store)
        let calendar = Calendar.current
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        var samples: [HKSample] = []
        func add(_ type: HKQuantityTypeIdentifier, _ unit: HKUnit, _ value: Double, at date: Date) {
            samples.append(HKQuantitySample(
                type: HKQuantityType(type), quantity: HKQuantity(unit: unit, doubleValue: value),
                start: date, end: date.addingTimeInterval(60)
            ))
        }
        for daysAgo in 1...20 {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: Date()))!
            add(.stepCount, .count(), 4000, at: day.addingTimeInterval(9 * 3600))
            add(.stepCount, .count(), 5000, at: day.addingTimeInterval(18 * 3600))
            add(.bodyMass, .gramUnit(with: .kilo), 60, at: day.addingTimeInterval(7 * 3600))
            add(.restingHeartRate, perMinute, 50, at: day.addingTimeInterval(8 * 3600))
            for meal in 0..<5 {
                add(.dietaryEnergyConsumed, .kilocalorie(), 450, at: day.addingTimeInterval(Double(8 + meal * 3) * 3600))
            }
            // Only one of five names its iron: too few to call it a total.
            add(.dietaryIron, .gramUnit(with: .milli), 2, at: day.addingTimeInterval(8 * 3600))
            for (index, stage) in [HKCategoryValueSleepAnalysis.asleepCore, .asleepDeep, .asleepREM].enumerated() {
                let start = day.addingTimeInterval(Double(index) * 2 * 3600)
                samples.append(HKCategorySample(
                    type: HKCategoryType(.sleepAnalysis), value: stage.rawValue, start: start,
                    end: start.addingTimeInterval(2 * 3600)
                ))
            }
        }
        try await store.save(samples)
    }

    /// Forty minutes, two days ago, with a pause of a minute.
    private static func addRun(to store: HKHealthStore) async throws {
        let start = Date().addingTimeInterval(-2 * 86400)
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .running
        configuration.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: start)
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        var samples: [HKSample] = []
        var locations: [CLLocation] = []
        for step in 0..<240 {
            let moment = start.addingTimeInterval(Double(step) * 10)
            samples.append(HKQuantitySample(
                type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: perMinute, doubleValue: 140 + Double(step % 20)),
                start: moment, end: moment
            ))
            samples.append(HKQuantitySample(
                type: HKQuantityType(.distanceWalkingRunning), quantity: HKQuantity(unit: .meter(), doubleValue: 30),
                start: moment, end: moment.addingTimeInterval(10)
            ))
            locations.append(CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 38.70 + Double(step) * 0.00027, longitude: -9.14),
                altitude: 10 + Double(step % 5), horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 3,
                timestamp: moment
            ))
        }
        try await builder.addSamples(samples)
        try await builder.addWorkoutEvents([
            HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: start.addingTimeInterval(600), duration: 0), metadata: nil),
            HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: start.addingTimeInterval(660), duration: 0), metadata: nil),
        ])
        try await builder.addMetadata([HKMetadataKeyTimeZone: TimeZone.current.identifier])
        try await builder.endCollection(at: start.addingTimeInterval(2400))
        guard let workout = try await builder.finishWorkout() else { return }
        let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
        try await route.insertRouteData(locations)
        try await route.finishRoute(with: workout, metadata: nil)
        // After the end, as a watch does.
        let after = [5.0, 60, 120].map { seconds in
            HKQuantitySample(
                type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: perMinute, doubleValue: 155 - seconds / 3),
                start: workout.endDate.addingTimeInterval(seconds), end: workout.endDate.addingTimeInterval(seconds)
            )
        }
        try await store.save(after)
    }
}
#endif

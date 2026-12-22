#if canImport(CoreLocation)
import CoreLocation
import Foundation
import LoopbackAPI

/// The arithmetic on a workout's measurements. No Health in here, so all of
/// it can be tested.
enum WorkoutMath {
    // MARK: - Pauses

    /// When the workout stood still. An automatic pause stops the clock as
    /// one by hand does, so both count, and one inside the other counts once.
    static func pauses(in events: [WorkoutEvent], workoutEnd: Date) -> [DateInterval] {
        var found: [DateInterval] = []
        for (pause, resume) in [("pause", "resume"), ("motionPaused", "motionResumed")] {
            var start: Date?
            for event in events.sorted(by: { $0.startDate < $1.startDate }) {
                if event.type == pause, start == nil {
                    start = event.startDate
                } else if event.type == resume, let from = start {
                    if event.startDate > from { found.append(DateInterval(start: from, end: event.startDate)) }
                    start = nil
                }
            }
            // Never resumed: it lasted until the end.
            if let start, workoutEnd > start { found.append(DateInterval(start: start, end: workoutEnd)) }
        }
        return merged(found)
    }

    private static func merged(_ intervals: [DateInterval]) -> [DateInterval] {
        intervals.sorted { $0.start < $1.start }.reduce(into: []) { result, next in
            if let last = result.last, next.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, next.end))
            } else {
                result.append(next)
            }
        }
    }

    // MARK: - Splits

    /// Cuts a route into kilometres. A last part of 50 metres or less is
    /// left out. Nil without a route.
    static func splits(
        route: [RoutePoint], heartRate: [Sample], cadence: [Sample], power: [Sample], pauses: [DateInterval]
    ) -> [Split]? {
        guard route.count >= 2 else { return nil }
        var splits: [Split] = []
        var first = 0
        var distance = 0.0

        func close(at last: Int) {
            let (start, end) = (route[first].timestamp, route[last].timestamp)
            let paused = pauses.reduce(0.0) { total, pause in
                total + max(0, min(end, pause.end).timeIntervalSince(max(start, pause.start)))
            }
            let duration = max(0, end.timeIntervalSince(start) - paused)
            var (gain, loss) = (0.0, 0.0)
            for index in (first + 1)...last {
                let climb = route[index].altitude - route[index - 1].altitude
                if climb > 0 { gain += climb } else { loss -= climb }
            }
            // The heart rate goes on being measured in a pause, and falls.
            func average(_ samples: [Sample]) -> Double? {
                let values = samples.filter { sample in
                    sample.timestamp >= start && sample.timestamp <= end
                        && !pauses.contains { $0.contains(sample.timestamp) }
                }.map(\.value)
                return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
            }
            splits.append(Split(
                index: splits.count + 1, distance: distance, duration: duration, pace: duration / (distance / 1000),
                averageHeartRate: average(heartRate), averageCadence: average(cadence), averagePower: average(power),
                elevationGain: gain > 0 ? gain : nil, elevationLoss: loss > 0 ? loss : nil,
                startDate: start, endDate: end
            ))
            first = last
            distance = 0
        }

        for index in 1..<route.count {
            let from = CLLocation(latitude: route[index - 1].latitude, longitude: route[index - 1].longitude)
            let to = CLLocation(latitude: route[index].latitude, longitude: route[index].longitude)
            distance += to.distance(from: from)
            if distance >= 1000 { close(at: index) }
        }
        if distance > 50 { close(at: route.count - 1) }
        return splits
    }

    // MARK: - Recovery

    struct Recovery: Equatable {
        let atEnd: Double
        let afterOneMinute: Double
        let afterTwoMinutes: Double?
    }

    /// The heart rate as a workout ended and in the two minutes after. Nil
    /// rather than misleading: without a reading close to the end or to the
    /// first minute, and when the athlete had stood still before ending it.
    static func recovery(samples: [Sample], workoutEnd: Date, pauses: [DateInterval]) -> Recovery? {
        if let last = pauses.max(by: { $0.end < $1.end }),
           last.end >= workoutEnd.addingTimeInterval(-1), last.duration > 30 { return nil }
        let samples = samples.filter { $0.value > 0 }
        let atEnd = samples
            .filter { (-20...2).contains($0.timestamp.timeIntervalSince(workoutEnd)) }
            .max { $0.timestamp < $1.timestamp }
        func reading(after seconds: Double) -> Double? {
            func gap(_ sample: Sample) -> Double {
                abs(sample.timestamp.timeIntervalSince(workoutEnd) - seconds)
            }
            return samples.filter { gap($0) <= 10 }.min { gap($0) < gap($1) }?.value
        }
        guard let atEnd, let one = reading(after: 60) else { return nil }
        return Recovery(atEnd: atEnd.value, afterOneMinute: one, afterTwoMinutes: reading(after: 120))
    }

    // MARK: - Size

    /// At most `limit` items, evenly spread, the first and the last included.
    static func thinned<T>(_ items: [T], to limit: Int) -> [T] {
        guard items.count > limit, limit >= 2 else { return items }
        let step = Double(items.count - 1) / Double(limit - 1)
        return (0..<limit).map { items[Int((Double($0) * step).rounded())] }
    }

    // MARK: - The same workout twice

    struct Candidate: Equatable {
        let id: UUID
        let start: Date
        let end: Date
        /// Health knows what kind of workout it was.
        let isSpecific: Bool
    }

    /// Two apps can record one workout. Of two that overlap by more than
    /// nine tenths one is kept: the one whose kind is known, else the later.
    static func withoutDuplicates(_ workouts: [Candidate]) -> [Candidate] {
        var kept: [Candidate] = []
        for workout in workouts.sorted(by: { $0.start > $1.start }) {
            // Newest first, so nothing before one that starts after this
            // workout's end can overlap it.
            var twin: Int?
            for index in kept.indices.reversed() {
                if kept[index].start >= workout.end { break }
                if overlap(kept[index], workout) > 0.9 { twin = index; break }
            }
            if let twin {
                if workout.isSpecific, !kept[twin].isSpecific { kept[twin] = workout }
            } else {
                kept.append(workout)
            }
        }
        return kept
    }

    private static func overlap(_ a: Candidate, _ b: Candidate) -> Double {
        let shared = min(a.end, b.end).timeIntervalSince(max(a.start, b.start))
        let shorter = min(a.end.timeIntervalSince(a.start), b.end.timeIntervalSince(b.start))
        return shared > 0 && shorter > 0 ? shared / shorter : 0
    }
}
#endif

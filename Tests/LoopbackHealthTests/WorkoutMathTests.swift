#if canImport(CoreLocation)
import Foundation
import LoopbackAPI
import Testing
@testable import LoopbackHealth

@Suite struct WorkoutMathTests {
    private let start = Date(timeIntervalSince1970: 1_770_000_000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    private func event(_ type: String, _ seconds: Double) -> WorkoutEvent {
        WorkoutEvent(type: type, startDate: at(seconds), endDate: at(seconds))
    }

    /// North along a meridian at 4 m/s, a point every 10 seconds.
    private func route(_ points: Int) -> [RoutePoint] {
        (0..<points).map {
            RoutePoint(
                timestamp: at(Double($0) * 10), latitude: 38.7 + Double($0) * 40 / 111_010, longitude: -9.1,
                altitude: Double($0 % 2)
            )
        }
    }

    @Test func countsAPauseInsideAPauseOnce() {
        let pauses = WorkoutMath.pauses(in: [
            event("pause", 100), event("motionPaused", 90), event("resume", 150), event("motionResumed", 130),
            event("lap", 140),
        ], workoutEnd: at(1000))
        #expect(pauses == [DateInterval(start: at(90), end: at(150))])
    }

    @Test func aPauseWithoutAResumeLastsToTheEnd() {
        #expect(WorkoutMath.pauses(in: [event("pause", 900)], workoutEnd: at(1000)).first?.duration == 100)
    }

    @Test func cutsKilometres() throws {
        let splits = try #require(WorkoutMath.splits(
            route: route(64), heartRate: [], cadence: [], power: [], pauses: []
        ))
        #expect(splits.count == 3)
        #expect(abs(splits[0].pace - 250) < 2)
        #expect(splits[0].endDate == splits[1].startDate)
        #expect(splits[2].distance < 1000)
    }

    @Test func aPauseCountsForNeitherPaceNorHeartRate() throws {
        let pause = DateInterval(start: at(100), end: at(150))
        let split = try #require(WorkoutMath.splits(
            route: route(27),
            heartRate: [Sample(timestamp: at(50), value: 150), Sample(timestamp: at(120), value: 100)],
            cadence: [], power: [], pauses: [pause]
        )?.first)
        #expect(split.averageHeartRate == 150)
        #expect(abs(split.duration - (split.endDate.timeIntervalSince(split.startDate) - 50)) < 0.001)
    }

    @Test func noRouteNoSplits() {
        #expect(WorkoutMath.splits(route: [], heartRate: [], cadence: [], power: [], pauses: []) == nil)
    }

    @Test func measuresRecovery() {
        let samples = [(-5.0, 170.0), (58, 140), (119, 120)].map { Sample(timestamp: at($0.0), value: $0.1) }
        #expect(WorkoutMath.recovery(samples: samples, workoutEnd: start, pauses: [])
            == .init(atEnd: 170, afterOneMinute: 140, afterTwoMinutes: 120))
        // Stood still for a minute before ending it.
        #expect(WorkoutMath.recovery(
            samples: samples, workoutEnd: start, pauses: [DateInterval(start: at(-60), end: start)]
        ) == nil)
        #expect(WorkoutMath.recovery(samples: [samples[0]], workoutEnd: start, pauses: []) == nil)
    }

    @Test func thinsOutKeepingTheEnds() {
        let thinned = WorkoutMath.thinned(Array(0..<5000), to: 1800)
        #expect(thinned.count == 1800)
        #expect(thinned.first == 0 && thinned.last == 4999)
        #expect(WorkoutMath.thinned([1, 2], to: 1800) == [1, 2])
    }

    @Test func keepsOneOfTwoRecordings() {
        let vague = WorkoutMath.Candidate(id: UUID(), start: at(10), end: at(1800), isSpecific: false)
        let run = WorkoutMath.Candidate(id: UUID(), start: at(0), end: at(1810), isSpecific: true)
        let later = WorkoutMath.Candidate(id: UUID(), start: at(1700), end: at(3000), isSpecific: true)
        #expect(WorkoutMath.withoutDuplicates([vague, run, later]) == [later, run])
    }
}
#endif

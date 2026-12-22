import Foundation

/// What one round of syncing did.
public struct SyncReport: Sendable, Equatable {
    public enum Part: String, Sendable, CaseIterable {
        case workouts, dailyMetrics, sleep, nutrition
    }

    public struct Failure: Sendable, Equatable {
        public let part: Part
        /// For a log or a settings screen.
        public let message: String
        /// The next round tries again by itself and has a fair chance.
        public let isTemporary: Bool
    }

    public internal(set) var finishedAt = Date()
    public internal(set) var workoutsSent = 0
    public internal(set) var metricDaysSent = 0
    public internal(set) var newSleepSamples = 0
    public internal(set) var nutritionDaysSent = 0
    public internal(set) var failures: [Failure] = []
    /// The phone was locked, which keeps Health closed. Not a failure: it
    /// happens in the background, and the next round makes up for it.
    public internal(set) var wasLocked = false

    public var succeeded: Bool { failures.isEmpty && !wasLocked }

    mutating func add(_ other: SyncReport) {
        finishedAt = max(finishedAt, other.finishedAt)
        workoutsSent += other.workoutsSent
        metricDaysSent += other.metricDaysSent
        newSleepSamples += other.newSleepSamples
        nutritionDaysSent += other.nutritionDaysSent
        // A part that ran again replaces what it said before.
        let again = Set(other.failures.map(\.part))
        failures = failures.filter { !again.contains($0.part) } + other.failures
        wasLocked = wasLocked || other.wasLocked
    }
}

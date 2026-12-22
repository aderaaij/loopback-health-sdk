import Foundation

/// Which sessions the watch has room for. Apart from WorkoutKit, so it can be
/// tested.
struct SessionPlacement {
    struct OnWatch: Equatable {
        let id: UUID
        let day: Date
        let isComplete: Bool
    }

    /// How long a session stays on the watch after its day, while there is
    /// room: the Workout app offers it for some days, for a run done late.
    static let daysKept = 14

    /// The session that has to leave a full watch for one on `day`. First the
    /// oldest from more than two weeks ago, then the open one furthest ahead
    /// if that is later still. Nil when the new one is itself the furthest.
    static func sessionToRemove(for day: Date, from onWatch: [OnWatch], now: Date, calendar: Calendar) -> UUID? {
        let today = calendar.startOfDay(for: now)
        if let cutoff = calendar.date(byAdding: .day, value: -daysKept, to: today),
           let oldest = onWatch.filter({ $0.day < cutoff }).min(by: { $0.day < $1.day }) {
            return oldest.id
        }
        guard day >= today else { return nil }
        return onWatch.filter { !$0.isComplete && $0.day > day }.max { $0.day < $1.day }?.id
    }
}

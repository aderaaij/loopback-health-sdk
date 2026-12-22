import Foundation
import LoopbackAPI

/// What `HealthSync` remembers between launches, for one account.
struct SyncState: Codable, Equatable, Sendable {
    struct SentWorkout: Codable, Equatable, Sendable {
        /// The session the server counts it for. Sent along when the workout
        /// goes again, because leaving it out would undo the link.
        var session: UUID?
        /// Set when it went out so soon after its end that some figures can
        /// have been missing: when to send it again.
        var sendAgainAfter: Date?
    }

    enum History: Codable, Equatable, Sendable {
        case attempted(times: Int)
        case done
    }

    var sharing: Set<DataDomain> = [.training]
    var workouts: [UUID: SentWorkout] = [:]
    /// The server's own list of workouts has been read into `workouts`.
    var knowsServerWorkouts = false
    var metricsSyncedAt: Date?
    var nutritionSyncedAt: Date?
    /// Where Health's log of new sleep samples was left.
    var sleepAnchor: Data?
    var history: [DataDomain: History] = [:]

    /// Heart rate after the end, effort and VO2 max reach Health some minutes
    /// after the workout does.
    static let settleTime: TimeInterval = 15 * 60
    /// How often a year of history is looked for. Health answers "nothing"
    /// both when there is nothing and before the athlete has said yes, so an
    /// empty answer is not believed the first time.
    static let historyAttempts = 3

    func needsHistory(_ domain: DataDomain) -> Bool {
        domain != .training && sharing.contains(domain) && history[domain] != .done
    }

    mutating func noteHistory(_ domain: DataDomain, found: Bool) {
        var times = 1
        if case .attempted(let before) = history[domain] { times = before + 1 }
        history[domain] = found || times >= Self.historyAttempts ? .done : .attempted(times: times)
    }

    /// The history of this domain is to be looked for from scratch.
    mutating func forgetHistory(of domain: DataDomain) {
        history[domain] = nil
        if domain == .recovery { sleepAnchor = nil }
    }

    mutating func noteSent(_ id: UUID, ended: Date, session: UUID?, now: Date) {
        let settled = ended.addingTimeInterval(Self.settleTime)
        workouts[id] = SentWorkout(session: session, sendAgainAfter: now < settled ? settled : nil)
    }

    func shouldSend(_ id: UUID, now: Date) -> Bool {
        guard let sent = workouts[id] else { return true }
        return sent.sendAgainAfter.map { $0 <= now } ?? false
    }

    /// The first day to read again: a week before the last time it worked.
    /// Food is logged late, and a watch can take days to hand over. Always a
    /// day's first moment, because the totals sent replace whole days.
    static func windowStart(lastSync: Date?, now: Date, calendar: Calendar) -> Date {
        let from = min(lastSync ?? now, now)
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: -7, to: from) ?? from)
    }
}

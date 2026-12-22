import Foundation

/// A training plan. The coach writes them.
public struct TrainingPlan: Decodable, Sendable, Identifiable {
    /// How many of its sessions were done.
    public struct Progress: Decodable, Hashable, Sendable {
        public let runsTotal: Int
        public let runsCompleted: Int
        public let runsSkipped: Int
        public let runsRemaining: Int
    }

    public struct Race: Decodable, Hashable, Sendable {
        public let name: String?
        public let date: CalendarDay
        /// "A" for the race the plan builds to, "B" for one on the way.
        public let priority: String
        /// Metres.
        public let distance: Double?
        /// Seconds.
        public let targetTime: Double?
        /// Seconds per kilometre.
        public let targetPace: Double?
    }

    public let id: UUID
    public let name: String
    /// "running" or "strength", mostly.
    public let activityType: String
    /// "active", "completed", "archived", or a plan that hasn't started.
    public let status: String
    public let startDate: CalendarDay
    public let endDate: CalendarDay?
    public let description: String?
    /// Goals, phases, guardrails and whatever else the coach wrote. It has no
    /// fixed shape: read from it with care. Keys are as the server has them.
    public let metadata: JSONValue?
    public let progress: Progress?
    /// It looks done: a moment to ask the athlete how it went.
    public let finishable: Bool?
    public let races: [Race]?
}

/// A planned session as the plan lists it.
public struct PlannedSession: Decodable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let description: String?
    public let activityType: String
    /// See `SessionStatus`.
    public let status: String
    public let scheduledDate: Date?
    public let planId: UUID?
    public let completedAt: Date?
}

/// One line of the agenda, a run or a strength session.
public struct CalendarEntry: Decodable, Hashable, Sendable {
    public let date: CalendarDay
    /// "run" or "strength".
    public let kind: String
    public let title: String
    public let activityType: String?
    public let status: String?
    public let planId: UUID?
    public let planName: String?
    /// The planned session, for a run.
    public let queueId: UUID?
    public let completed: Bool
    /// A run and a strength session fall on the same day.
    public let conflict: Bool
}

/// Something the coach should remember about the athlete.
public struct PlanNote: Decodable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case decision, preference, constraint, observation, blocker, feedback
        case lifeContext = "life_context"
    }

    public let id: UUID
    public let kind: Kind
    public let summary: String
    public let body: String?
    /// 1 to 3, 3 the most important.
    public let importance: Int
    public let planId: UUID?
    public let conversationId: String?
}

extension LoopbackClient {
    /// All plans, or the ones with a status, as "active".
    public func plans(status: String? = nil) async throws -> [TrainingPlan] {
        try await list("api/plans", query: status.map { ["status": $0] } ?? [:])
    }

    public func plan(id: UUID) async throws -> TrainingPlan {
        try await value(.get, "api/plans/\(id.uuidString)")
    }

    public func sessions(ofPlan id: UUID) async throws -> [PlannedSession] {
        try await list("api/plans/\(id.uuidString)/workouts")
    }

    /// Wraps up a plan. The coach reads the feedback when it makes the next one.
    /// - Parameter rating: 1 to 5.
    public func completePlan(id: UUID, feedback: String? = nil, rating: Int? = nil) async throws {
        struct Body: Encodable { let feedback: String?; let rating: Int? }
        try await send(
            .post, "api/plans/\(id.uuidString)/complete", body: encode(Body(feedback: feedback, rating: rating))
        )
    }

    /// Runs and strength sessions by day. Four weeks from today when no days
    /// are given.
    public func calendar(from: CalendarDay? = nil, to: CalendarDay? = nil) async throws -> [CalendarEntry] {
        struct Answer: Decodable, Sendable { let entries: LossyList<CalendarEntry> }
        var query: [String: String] = [:]
        query["from"] = from?.description
        query["to"] = to?.description
        return try await value(.get, "api/schedule/calendar", query: query, as: Answer.self).entries.elements
    }

    public func planNotes(limit: Int = 50) async throws -> [PlanNote] {
        try await list("api/plan-notes", query: ["limit": String(limit)])
    }

    /// - Parameter summary: at most 280 characters.
    @discardableResult
    public func addPlanNote(
        _ kind: PlanNote.Kind, summary: String, body: String? = nil, importance: Int = 2, plan: UUID? = nil
    ) async throws -> PlanNote {
        struct Body: Encodable {
            let kind: PlanNote.Kind
            let summary: String
            let body: String?
            let importance: Int
            let planId: UUID?
        }
        return try await value(.post, "api/plan-notes", body: encode(
            Body(kind: kind, summary: summary, body: body, importance: importance, planId: plan)
        ))
    }
}

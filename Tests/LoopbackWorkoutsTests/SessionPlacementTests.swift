import Foundation
import Testing
@testable import LoopbackWorkouts

@Suite struct SessionPlacementTests {
    private let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    private func session(_ days: Int, done: Bool = false) -> SessionPlacement.OnWatch {
        .init(id: UUID(), day: day(days), isComplete: done)
    }
    private func day(_ days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))!
    }
    private func leaving(for days: Int, _ onWatch: [SessionPlacement.OnWatch]) -> UUID? {
        SessionPlacement.sessionToRemove(for: day(days), from: onWatch, now: now, calendar: calendar)
    }

    @Test func theOldestGoesFirst() {
        let old = [session(-20), session(-30, done: true), session(40)]
        #expect(leaving(for: 5, old) == old[1].id)
    }

    @Test func thenTheFurthestAhead() {
        let sessions = [session(-3), session(10), session(40), session(50, done: true)]
        #expect(leaving(for: 5, sessions) == sessions[2].id)
    }

    @Test func theFurthestItselfWaits() {
        #expect(leaving(for: 60, [session(10), session(40)]) == nil)
        #expect(leaving(for: -1, [session(10)]) == nil)
    }
}

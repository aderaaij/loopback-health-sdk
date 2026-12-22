import Foundation
import LoopbackAPI
import Testing
@testable import LoopbackHealth

@Suite struct SyncStateTests {
    private let now = Date(timeIntervalSince1970: 1_770_000_000)

    @Test func sendsAFreshWorkoutTwice() {
        var state = SyncState()
        let id = UUID()
        #expect(state.shouldSend(id, now: now))
        state.noteSent(id, ended: now.addingTimeInterval(-60), session: nil, now: now)
        #expect(!state.shouldSend(id, now: now))
        let later = now.addingTimeInterval(16 * 60)
        #expect(state.shouldSend(id, now: later))
        state.noteSent(id, ended: now.addingTimeInterval(-60), session: nil, now: later)
        #expect(!state.shouldSend(id, now: .distantFuture))
    }

    @Test func leavesAloneWhatTheServerHasAlready() {
        var state = SyncState()
        let id = UUID()
        state.workouts[id] = .init(session: UUID())
        #expect(!state.shouldSend(id, now: now))
    }

    @Test func looksForHistoryUntilItFindsSome() {
        var state = SyncState()
        #expect(!state.needsHistory(.recovery))
        state.sharing = [.training, .recovery]
        #expect(state.needsHistory(.recovery))
        state.noteHistory(.recovery, found: false)
        #expect(state.needsHistory(.recovery))
        state.noteHistory(.recovery, found: true)
        #expect(!state.needsHistory(.recovery))
    }

    @Test func givesUpOnHistoryThatIsNotThere() {
        var state = SyncState()
        state.sharing = [.nutrition]
        for _ in 0..<SyncState.historyAttempts { state.noteHistory(.nutrition, found: false) }
        #expect(!state.needsHistory(.nutrition))
        #expect(!state.needsHistory(.training))
        state.forgetHistory(of: .nutrition)
        #expect(state.needsHistory(.nutrition))
    }

    @Test func aWindowOpensAtTheStartOfADay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Lisbon")!
        let start = SyncState.windowStart(lastSync: now.addingTimeInterval(-10 * 86400), now: now, calendar: calendar)
        #expect(calendar.startOfDay(for: start) == start)
        #expect(calendar.dateComponents([.day], from: start, to: now).day == 17)
        // A clock that was set back must not leave a gap.
        let ahead = SyncState.windowStart(lastSync: .distantFuture, now: now, calendar: calendar)
        #expect(ahead < now)
    }

    @Test func survivesBeingSaved() throws {
        var state = SyncState()
        state.sharing = [.training, .body]
        state.noteSent(UUID(), ended: now, session: UUID(), now: now)
        state.noteHistory(.body, found: false)
        #expect(try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(state)) == state)
    }

    @Test func aFewLabelsAreNoTotal() {
        #expect(!NutritionRules.isCovered(entries: 10, naming: 2))
        #expect(NutritionRules.isCovered(entries: 10, naming: 8))
        #expect(!NutritionRules.isCovered(entries: nil, naming: 3))
    }

    @Test func aReportReplacesAnEarlierFailure() {
        var report = SyncReport()
        report.workoutsSent = 1
        report.failures = [.init(part: .sleep, message: "a", isTemporary: true)]
        var next = SyncReport()
        next.workoutsSent = 2
        next.failures = [.init(part: .sleep, message: "b", isTemporary: true)]
        report.add(next)
        #expect(report.workoutsSent == 3)
        #expect(report.failures.map(\.message) == ["b"])
    }
}

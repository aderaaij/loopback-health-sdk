#if os(iOS)
import Foundation
import LoopbackAPI
import Testing
import WorkoutKit
@testable import LoopbackWorkouts

@Suite struct SessionBuilderTests {
    private func session(_ steps: [SessionComposition.Step], iterations: Int = 1) -> SessionComposition {
        SessionComposition(
            displayName: "6 x 400", scheduledDate: Date(timeIntervalSince1970: 1_770_000_000),
            warmup: .init(goal: .init(type: "time", value: 10, unit: "minutes")),
            blocks: [.init(iterations: iterations, steps: steps)], cooldown: .init(goal: .init(type: "open"))
        )
    }

    @Test func buildsIntervals() throws {
        let source = session([
            .init(purpose: "work", goal: .init(type: "distance", value: 400, unit: "meters"),
                  alert: .init(type: "speed", min: 4, max: 4.5, unit: "metersPerSecond")),
            .init(purpose: "recovery", goal: .init(type: "time", value: 90, unit: "seconds")),
        ], iterations: 6)
        let workout = SessionBuilder.workout(for: source)
        #expect(workout.activity == .running)
        #expect(workout.location == .outdoor)
        #expect(workout.warmup?.goal == .time(10, .minutes))
        #expect(workout.cooldown?.goal == .open)
        let block = try #require(workout.blocks.first)
        #expect(block.iterations == 6)
        #expect(block.steps.map(\.purpose) == [.work, .recovery])
        #expect(block.steps[0].step.goal == .distance(400, .meters))
        #expect(block.steps[0].step.alert is SpeedRangeAlert)
        #expect(SessionBuilder.plan(for: source).id == source.id)
    }

    @Test func aRangeTheWrongWayRoundIsTurned() throws {
        let workout = SessionBuilder.workout(for: session([
            .init(purpose: "work", goal: .init(type: "open"), alert: .init(type: "heartRate", min: 150, max: 130)),
        ]))
        #expect(workout.blocks.first?.steps.first?.step.alert is HeartRateRangeAlert)
    }

    @Test func unknownWordsGetADefault() throws {
        let step = try #require(SessionBuilder.workout(for: session([
            .init(purpose: "float", goal: .init(type: "laps", value: 3), alert: .init(type: "mood")),
        ])).blocks.first?.steps.first)
        #expect(step.purpose == .work)
        #expect(step.step.goal == .open)
        #expect(step.step.alert == nil)
    }
}
#endif

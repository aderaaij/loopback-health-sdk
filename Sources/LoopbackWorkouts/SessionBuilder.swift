#if os(iOS)
import HealthKit
import LoopbackAPI
import WorkoutKit

/// Turns a session into one for the Workout app. A word it doesn't know, from
/// a newer server, gets a sensible default instead of an error.
public enum SessionBuilder {
    /// The plan carries the session's own id. That is how a finished workout
    /// is recognized later.
    public static func plan(for session: SessionComposition) -> WorkoutPlan {
        WorkoutPlan(.custom(workout(for: session)), id: session.id)
    }

    public static func workout(for session: SessionComposition) -> CustomWorkout {
        CustomWorkout(
            activity: activity(session.activityType),
            location: session.location == "indoor" ? .indoor : session.location == "outdoor" ? .outdoor : .unknown,
            displayName: session.displayName,
            warmup: session.warmup.map { WorkoutStep(goal: goal($0.goal), alert: alert($0.alert)) },
            blocks: session.blocks.map { block in
                IntervalBlock(
                    steps: block.steps.map { step in
                        IntervalStep(
                            step.purpose == "recovery" || step.purpose == "rest" ? .recovery : .work,
                            goal: goal(step.goal), alert: alert(step.alert)
                        )
                    },
                    iterations: max(1, block.iterations)
                )
            },
            cooldown: session.cooldown.map { WorkoutStep(goal: goal($0.goal), alert: alert($0.alert)) }
        )
    }

    private static func activity(_ name: String) -> HKWorkoutActivityType {
        switch name {
        case "cycling": .cycling
        case "walking": .walking
        case "hiking": .hiking
        case "swimming": .swimming
        default: .running
        }
    }

    private static func goal(_ goal: SessionComposition.Goal) -> WorkoutGoal {
        guard let value = goal.value, value > 0 else { return .open }
        switch goal.type {
        case "distance":
            return .distance(value, goal.unit == "kilometers" ? .kilometers : goal.unit == "miles" ? .miles : .meters)
        case "time":
            return .time(value, goal.unit == "minutes" ? .minutes : .seconds)
        case "energy":
            return .energy(value, .kilocalories)
        default:
            return .open
        }
    }

    private static func alert(_ alert: SessionComposition.Alert?) -> (any WorkoutAlert)? {
        guard let alert else { return nil }
        // Written the wrong way round, a range would stop the app.
        let range: ClosedRange<Double>? = if let min = alert.min, let max = alert.max {
            Swift.min(min, max)...Swift.max(min, max)
        } else { nil }
        switch alert.type {
        case "speed":
            guard let range else { return nil }
            let unit: UnitSpeed = alert.unit == "kilometersPerHour" ? .kilometersPerHour : .metersPerSecond
            return SpeedRangeAlert(
                target: Measurement(value: range.lowerBound, unit: unit)...Measurement(value: range.upperBound, unit: unit),
                metric: .current
            )
        case "heartRate": return range.map { HeartRateRangeAlert.heartRate($0) }
        case "heartRateZone": return alert.zone.map { HeartRateZoneAlert(zone: $0) }
        case "cadence": return range.map { CadenceRangeAlert.cadence($0) }
        case "power": return range.map { PowerRangeAlert.power($0, unit: .watts) }
        case "powerZone": return alert.zone.map { PowerZoneAlert.power(zone: $0) }
        default: return nil
        }
    }
}
#endif

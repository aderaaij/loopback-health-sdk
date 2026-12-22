#if os(iOS)
import HealthKit
import LoopbackAPI

extension DataDomain {
    /// What is read from Health for this domain, and so asked permission for.
    /// Every type that is read has to be here: Health fails a query for a
    /// type it never asked about.
    public var healthTypes: Set<HKObjectType> {
        switch self {
        case .training:
            [
                HKObjectType.workoutType(), HKSeriesType.workoutRoute(),
                HKQuantityType(.heartRate), HKQuantityType(.runningSpeed), HKQuantityType(.runningPower),
                HKQuantityType(.runningStrideLength), HKQuantityType(.runningVerticalOscillation),
                HKQuantityType(.runningGroundContactTime), HKQuantityType(.workoutEffortScore),
                HKQuantityType(.estimatedWorkoutEffortScore),
            ]
        case .recovery:
            [
                HKCategoryType(.sleepAnalysis), HKQuantityType(.restingHeartRate),
                HKQuantityType(.heartRateVariabilitySDNN), HKQuantityType(.respiratoryRate),
                HKQuantityType(.oxygenSaturation), HKQuantityType(.appleSleepingWristTemperature),
            ]
        case .body:
            [
                HKQuantityType(.bodyMass), HKQuantityType(.bodyFatPercentage),
                HKQuantityType(.leanBodyMass), HKQuantityType(.vo2Max),
            ]
        case .activity:
            [
                HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKQuantityType(.basalEnergyBurned),
            ]
        case .nutrition:
            Set((Nutrient.totals.map(\.type) + Nutrient.micros.map(\.type)).map { HKQuantityType($0) })
        }
    }

    /// The types iOS wakes the app for. One stands in for its whole domain
    /// where the others arrive along with it.
    var observedTypes: [(type: HKSampleType, frequency: HKUpdateFrequency)] {
        switch self {
        case .training: [(HKObjectType.workoutType(), .immediate)]
        case .recovery: [
            (HKCategoryType(.sleepAnalysis), .hourly), (HKQuantityType(.restingHeartRate), .hourly),
            (HKQuantityType(.heartRateVariabilitySDNN), .hourly),
        ]
        case .body: [(HKQuantityType(.bodyMass), .immediate)]
        case .activity: [(HKQuantityType(.stepCount), .hourly), (HKQuantityType(.activeEnergyBurned), .hourly)]
        case .nutrition: [(HKQuantityType(.dietaryEnergyConsumed), .hourly)]
        }
    }
}

/// Where a nutrient is in Health, and where it goes.
struct Nutrient: Sendable {
    let type: HKQuantityTypeIdentifier
    let unit: HKUnit
    let field: Field

    enum Field: Sendable {
        case total(@Sendable (inout DailyNutrition, Double) -> Void)
        case micro(String)
    }

    private static let mg = HKUnit.gramUnit(with: .milli)

    static let totals: [Nutrient] = [
        Nutrient(type: .dietaryEnergyConsumed, unit: .kilocalorie(), field: .total { $0.energyKcal = $1 }),
        Nutrient(type: .dietaryCarbohydrates, unit: .gram(), field: .total { $0.carbsG = $1 }),
        Nutrient(type: .dietaryProtein, unit: .gram(), field: .total { $0.proteinG = $1 }),
        Nutrient(type: .dietaryFatTotal, unit: .gram(), field: .total { $0.fatG = $1 }),
        Nutrient(type: .dietaryFatSaturated, unit: .gram(), field: .total { $0.saturatedFatG = $1 }),
        Nutrient(type: .dietaryFiber, unit: .gram(), field: .total { $0.fiberG = $1 }),
        Nutrient(type: .dietarySugar, unit: .gram(), field: .total { $0.sugarG = $1 }),
        Nutrient(type: .dietarySodium, unit: mg, field: .total { $0.sodiumMg = $1 }),
        Nutrient(type: .dietaryPotassium, unit: mg, field: .total { $0.potassiumMg = $1 }),
        Nutrient(type: .dietaryCholesterol, unit: mg, field: .total { $0.cholesterolMg = $1 }),
        Nutrient(type: .dietaryWater, unit: .literUnit(with: .milli), field: .total { $0.waterMl = $1 }),
        Nutrient(type: .dietaryCaffeine, unit: mg, field: .total { $0.caffeineMg = $1 }),
    ]

    static let micros: [Nutrient] = [
        Nutrient(type: .dietaryIron, unit: mg, field: .micro("iron_mg")),
        Nutrient(type: .dietaryCalcium, unit: mg, field: .micro("calcium_mg")),
        Nutrient(type: .dietaryMagnesium, unit: mg, field: .micro("magnesium_mg")),
        Nutrient(type: .dietaryVitaminC, unit: mg, field: .micro("vitamin_c_mg")),
    ]
}
#endif

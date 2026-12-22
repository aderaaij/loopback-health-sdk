import Foundation

enum NutritionRules {
    /// The share of a day's entries that has to name a nutrient before its
    /// sum is sent. Food apps know the iron in a few products and not in the
    /// rest: their sum is no total for the day, and a coach reads it as a
    /// shortage.
    static let coverage = 0.8

    static func isCovered(entries: Int?, naming: Int?) -> Bool {
        guard let entries, entries > 0, let naming else { return false }
        return Double(naming) / Double(entries) >= coverage
    }
}

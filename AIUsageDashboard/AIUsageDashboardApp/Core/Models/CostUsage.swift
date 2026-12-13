import Foundation

public struct CostUsage: Sendable {
    /// A per-request charge is usable only when it is finite and nonnegative.
    public static func validAmount(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    public let amount: Double?
    public let currency: String?
    public let confidence: MetricConfidence
    /// Reported amounts by local calendar day, when the source dates individual charges.
    public let dailyAmounts: [Date: Double]?

    public init(
        amount: Double? = nil,
        currency: String? = nil,
        confidence: MetricConfidence,
        dailyAmounts: [Date: Double]? = nil
    ) {
        self.amount = amount
        self.currency = currency
        self.confidence = confidence
        self.dailyAmounts = dailyAmounts
    }
}

import Foundation

public struct CostUsage: Sendable {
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

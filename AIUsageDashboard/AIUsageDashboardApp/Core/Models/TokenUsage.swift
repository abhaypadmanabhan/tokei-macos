import Foundation
import CoreFoundation

enum TokenArithmetic {
    static func adding(_ lhs: Int, _ rhs: Int) -> Int {
        var overflowed = false
        return adding(lhs, rhs, overflowed: &overflowed)
    }

    static func adding(_ lhs: Int, _ rhs: Int, overflowed: inout Bool) -> Int {
        let (value, didOverflow) = lhs.addingReportingOverflow(rhs)
        guard didOverflow else { return value }
        overflowed = true
        return rhs >= 0 ? .max : .min
    }

    static func subtracting(_ lhs: Int, _ rhs: Int) -> Int {
        var overflowed = false
        return subtracting(lhs, rhs, overflowed: &overflowed)
    }

    static func subtracting(_ lhs: Int, _ rhs: Int, overflowed: inout Bool) -> Int {
        let (value, didOverflow) = lhs.subtractingReportingOverflow(rhs)
        guard didOverflow else { return value }
        overflowed = true
        return rhs >= 0 ? .min : .max
    }

    static func multiplied(_ lhs: Int, by rhs: Int, overflowed: inout Bool) -> Int {
        let (value, didOverflow) = lhs.multipliedReportingOverflow(by: rhs)
        guard didOverflow else { return value }
        overflowed = true
        return (lhs >= 0) == (rhs >= 0) ? .max : .min
    }

    static func sum<S: Sequence>(_ values: S) -> Int where S.Element == Int {
        var overflowed = false
        return sum(values, overflowed: &overflowed)
    }

    static func sum<S: Sequence>(_ values: S, overflowed: inout Bool) -> Int where S.Element == Int {
        values.reduce(0) { adding($0, $1, overflowed: &overflowed) }
    }
}

enum CheckedNumericConversion {
    static func integer(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        if let string = value as? String { return Int(string) }
        if let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return nil
        }
        if let integer = value as? Int { return integer }
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double.isFinite,
              double.rounded(.towardZero) == double,
              number.compare(NSNumber(value: Int.min)) != .orderedAscending,
              number.compare(NSNumber(value: Int.max)) != .orderedDescending else {
            return nil
        }
        return number.intValue
    }

    static func tokenCount(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return 0 }
        guard let integer = integer(value), integer >= 0 else { return nil }
        return integer
    }

    static func optionalTokenCount(_ value: Any?) -> (isValid: Bool, value: Int?) {
        guard let value, !(value is NSNull) else { return (true, nil) }
        guard let integer = integer(value), integer >= 0 else { return (false, nil) }
        return (true, integer)
    }
}

public struct TokenUsage: Sendable {
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let cacheReadTokens: Int?
    public let cacheCreationTokens: Int?
    /// The part of `cacheCreationTokens` written with Claude's 1-hour cache TTL, which is
    /// billed at a higher rate than the default 5-minute TTL. A subset, never an extra
    /// bucket: `totalTokens` does not add it. `nil` when the source does not split TTLs.
    public let cacheCreation1hTokens: Int?
    public let reasoningTokens: Int?
    /// The headline count every surface shows: input + output + cache writes + reasoning.
    /// Cache reads are excluded: they re-read context already counted once and can be 50x
    /// the new work (issue #80). Read them from `cacheReadTokens`. `nil` only when every
    /// field is `nil`, so a usage holding only cache reads is known-zero, not unavailable.
    public var totalTokens: Int? {
        let headline: [Int?] = [inputTokens, outputTokens, cacheCreationTokens, reasoningTokens]
        if headline.allSatisfy({ $0 == nil }), cacheReadTokens == nil { return nil }
        // Signed corrections (Copilot moving earlier input into cache reads) can leave a
        // window's headline below zero; a count of new work never goes negative.
        return max(0, signedHeadlineTokens)
    }

    /// The headline before the zero floor: a signed correction delta keeps its sign, so a
    /// day's running total can come back down to the headline (Copilot reclassification).
    var signedHeadlineTokens: Int {
        TokenArithmetic.sum([inputTokens, outputTokens, cacheCreationTokens, reasoningTokens].compactMap { $0 })
    }

    /// Every token kind including cache reads. Only for activity and overflow checks
    /// ("did anything happen", "is this priceable"); never shown as a headline.
    public var allTokensIncludingCacheReads: Int? {
        var overflowed = false
        return allTokensIncludingCacheReads(overflowed: &overflowed)
    }

    func allTokensIncludingCacheReads(overflowed: inout Bool) -> Int? {
        let all: [Int?] = [inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens, reasoningTokens]
        if all.allSatisfy({ $0 == nil }) { return nil }
        return TokenArithmetic.sum(all.compactMap { $0 }, overflowed: &overflowed)
    }
    public let confidence: MetricConfidence

    public init(
        inputTokens: Int? = nil,
        outputTokens: Int? = nil,
        cacheReadTokens: Int? = nil,
        cacheCreationTokens: Int? = nil,
        cacheCreation1hTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        confidence: MetricConfidence
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheCreation1hTokens = cacheCreation1hTokens
        self.reasoningTokens = reasoningTokens
        self.confidence = confidence
    }

    public static let unavailable = TokenUsage(confidence: .unavailable)

    public func merging(_ other: TokenUsage) -> TokenUsage {
        var overflowed = false
        return merging(other, overflowed: &overflowed)
    }

    func merging(_ other: TokenUsage, overflowed: inout Bool) -> TokenUsage {
        let merged = TokenUsage(
            inputTokens: TokenArithmetic.adding(
                inputTokens ?? 0,
                other.inputTokens ?? 0,
                overflowed: &overflowed
            ),
            outputTokens: TokenArithmetic.adding(
                outputTokens ?? 0,
                other.outputTokens ?? 0,
                overflowed: &overflowed
            ),
            cacheReadTokens: TokenArithmetic.adding(
                cacheReadTokens ?? 0,
                other.cacheReadTokens ?? 0,
                overflowed: &overflowed
            ),
            cacheCreationTokens: TokenArithmetic.adding(
                cacheCreationTokens ?? 0,
                other.cacheCreationTokens ?? 0,
                overflowed: &overflowed
            ),
            cacheCreation1hTokens: mergedSubset(
                cacheCreation1hTokens,
                other.cacheCreation1hTokens,
                overflowed: &overflowed
            ),
            reasoningTokens: TokenArithmetic.adding(
                reasoningTokens ?? 0,
                other.reasoningTokens ?? 0,
                overflowed: &overflowed
            ),
            confidence: minConfidence(confidence, other.confidence)
        )
        _ = merged.allTokensIncludingCacheReads(overflowed: &overflowed)
        return merged
    }

    /// A TTL split stays `nil` only when neither side reported one, so a merge never
    /// invents a split that no source made.
    private func mergedSubset(_ lhs: Int?, _ rhs: Int?, overflowed: inout Bool) -> Int? {
        if lhs == nil, rhs == nil { return nil }
        return TokenArithmetic.adding(lhs ?? 0, rhs ?? 0, overflowed: &overflowed)
    }

    private func minConfidence(_ a: MetricConfidence, _ b: MetricConfidence) -> MetricConfidence {
        let order: [MetricConfidence] = [.exact, .providerReported, .localParsed, .estimated, .unavailable]
        guard let ia = order.firstIndex(of: a), let ib = order.firstIndex(of: b) else { return .unavailable }
        return order[max(ia, ib)]
    }
}

enum UsageAggregation {
    /// Preserve an unavailable field as `nil` and take confidence from a usage that
    /// actually contributed numbers, rather than whichever provider happened to run first.
    static func sum(_ usages: [TokenUsage]) -> TokenUsage {
        func total(_ keyPath: KeyPath<TokenUsage, Int?>) -> Int? {
            let values = usages.compactMap { $0[keyPath: keyPath] }
            return values.isEmpty ? nil : TokenArithmetic.sum(values)
        }
        return TokenUsage(
            inputTokens: total(\.inputTokens),
            outputTokens: total(\.outputTokens),
            cacheReadTokens: total(\.cacheReadTokens),
            cacheCreationTokens: total(\.cacheCreationTokens),
            cacheCreation1hTokens: total(\.cacheCreation1hTokens),
            reasoningTokens: total(\.reasoningTokens),
            confidence: usages.first { $0.allTokensIncludingCacheReads != nil }?.confidence ?? .unavailable
        )
    }

    static func merge(_ totals: [[Date: Int]]) -> [Date: Int]? {
        guard !totals.isEmpty else { return nil }
        return totals.reduce(into: [:]) { merged, next in
            merged.merge(next, uniquingKeysWith: TokenArithmetic.adding)
        }
    }
}

import Foundation

extension CodingUserInfoKey {
    static let ignoringSyncTime = CodingUserInfoKey(rawValue: "usageStoreIgnoringSyncTime")!
}

private extension KeyedEncodingContainer {
    mutating func encodeSortedDates<Value: Encodable>(_ values: [Date: Value]?, forKey key: Key) throws {
        guard let values else { return }
        var pairs = nestedUnkeyedContainer(forKey: key)
        for date in values.keys.sorted() {
            try pairs.encode(date)
            try pairs.encode(values[date])
        }
    }
}

// MARK: - Raw-representable enums

extension ProviderID: Codable {}
extension AuthStatus: Codable {}
extension MetricConfidence: Codable {}
extension QuotaWindowType: Codable {}
extension ProviderWarning.Level: Codable {}
extension AccountQuotaStatus: Codable {}

extension FiredNotificationKey: Codable {
    private enum CodingKeys: String, CodingKey {
        case providerID, windowType, threshold, resetAt, bucketKey, accountID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            providerID: try container.decode(ProviderID.self, forKey: .providerID),
            windowType: try container.decode(QuotaWindowType.self, forKey: .windowType),
            threshold: try container.decode(Int.self, forKey: .threshold),
            resetAt: try container.decodeIfPresent(Date.self, forKey: .resetAt),
            bucketKey: try container.decodeIfPresent(String.self, forKey: .bucketKey),
            accountID: try container.decodeIfPresent(String.self, forKey: .accountID)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(providerID, forKey: .providerID)
        try container.encode(windowType, forKey: .windowType)
        try container.encode(threshold, forKey: .threshold)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
        try container.encodeIfPresent(bucketKey, forKey: .bucketKey)
        try container.encodeIfPresent(accountID, forKey: .accountID)
    }
}

extension QuotaSample: Codable {
    private enum CodingKeys: String, CodingKey {
        case providerID, accountID, windowType, bucketKey, usedPercent, used, limit, resetAt, sampledAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            providerID: try container.decode(ProviderID.self, forKey: .providerID),
            accountID: try container.decodeIfPresent(String.self, forKey: .accountID),
            windowType: try container.decode(QuotaWindowType.self, forKey: .windowType),
            bucketKey: try container.decode(String.self, forKey: .bucketKey),
            usedPercent: try container.decode(Double.self, forKey: .usedPercent),
            used: try container.decode(Double.self, forKey: .used),
            limit: try container.decode(Double.self, forKey: .limit),
            resetAt: try container.decodeIfPresent(Date.self, forKey: .resetAt),
            sampledAt: try container.decode(Date.self, forKey: .sampledAt)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(providerID, forKey: .providerID)
        try container.encodeIfPresent(accountID, forKey: .accountID)
        try container.encode(windowType, forKey: .windowType)
        try container.encode(bucketKey, forKey: .bucketKey)
        try container.encode(usedPercent, forKey: .usedPercent)
        try container.encode(used, forKey: .used)
        try container.encode(limit, forKey: .limit)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
        try container.encode(sampledAt, forKey: .sampledAt)
    }
}

// MARK: - Value types with custom Codable implementations
//
// Synthesized Codable conformance is only available in the same file as the
// declaration, so these conformances are implemented manually.

extension ProviderSnapshot: Codable {
    private enum CodingKeys: String, CodingKey {
        case providerID
        case displayName
        case authStatus
        case quotaWindows
        case todayUsage
        case weekUsage
        case monthUsage
        case lifetimeUsage
        case costUsage
        case warnings
        case lastSyncedAt
        case dailyTotals
        case hourlyTotals
        case dailyModelUsage
        case accounts
        case headlineAccountID
        case dailyCacheReadTotals
        case dailyAllKindTotals
        /// Written as `true` since issue #80: day and hour totals hold the headline only.
        case headlineExcludesCacheReads
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try container.decode(ProviderID.self, forKey: .providerID)
        displayName = try container.decode(String.self, forKey: .displayName)
        authStatus = try container.decode(AuthStatus.self, forKey: .authStatus)
        quotaWindows = try container.decode([QuotaWindow].self, forKey: .quotaWindows)
        todayUsage = try container.decode(TokenUsage.self, forKey: .todayUsage)
        weekUsage = try container.decode(TokenUsage.self, forKey: .weekUsage)
        monthUsage = try container.decodeIfPresent(TokenUsage.self, forKey: .monthUsage)
        lifetimeUsage = try container.decodeIfPresent(TokenUsage.self, forKey: .lifetimeUsage)
        costUsage = try container.decodeIfPresent(CostUsage.self, forKey: .costUsage)
        warnings = try container.decode([ProviderWarning].self, forKey: .warnings)
        lastSyncedAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        dailyModelUsage = try container.decodeIfPresent(
            [Date: [String: TokenUsage]].self,
            forKey: .dailyModelUsage
        )
        // Absent in snapshots written before multi-account support — decodes as nil.
        accounts = try container.decodeIfPresent([ProviderAccountUsage].self, forKey: .accounts)
        headlineAccountID = try container.decodeIfPresent(String.self, forKey: .headlineAccountID)
        let daily = try container.decodeIfPresent([Date: Int].self, forKey: .dailyTotals)
        let hourly = try container.decodeIfPresent([Date: Int].self, forKey: .hourlyTotals)
        let cacheReads = try container.decodeIfPresent([Date: Int].self, forKey: .dailyCacheReadTotals)
        let marked = try container.decodeIfPresent(Bool.self, forKey: .headlineExcludesCacheReads) == true
        if marked {
            dailyTotals = daily
            hourlyTotals = hourly
            dailyCacheReadTotals = cacheReads
            dailyAllKindTotals = try container.decodeIfPresent([Date: Int].self, forKey: .dailyAllKindTotals)
        } else {
            // Older providers saved all-kind totals. Keep unsplit days for dollar and
            // goal math, but only chart a day once its cache-read count is known.
            var knownReads = Self.modelCacheReads(dailyModelUsage)
            if let lastSyncedAt, let reads = todayUsage.cacheReadTokens {
                knownReads[Calendar.current.startOfDay(for: lastSyncedAt)] = reads
            }
            knownReads.merge(cacheReads ?? [:]) { _, explicit in explicit }
            let legacy = Self.splitLegacyDays(daily, reads: knownReads)
            dailyTotals = legacy.headline
            hourlyTotals = nil
            dailyCacheReadTotals = legacy.reads
            dailyAllKindTotals = legacy.unsplit
        }
    }

    private static func modelCacheReads(_ models: [Date: [String: TokenUsage]]?) -> [Date: Int] {
        (models ?? [:]).mapValues { day in
            TokenArithmetic.sum(day.values.compactMap(\.cacheReadTokens).map { max(0, $0) })
        }
    }

    private struct LegacyDays {
        let headline: [Date: Int]?
        let reads: [Date: Int]?
        let unsplit: [Date: Int]?
    }

    private static func splitLegacyDays(
        _ daily: [Date: Int]?, reads: [Date: Int]
    ) -> LegacyDays {
        var headline: [Date: Int] = [:]
        var cache: [Date: Int] = [:]
        var unsplit: [Date: Int] = [:]
        for (day, total) in daily ?? [:] {
            if let known = reads[day], known >= 0, known <= total {
                headline[day] = total - known
                cache[day] = known
            } else if total == 0 {
                headline[day] = 0
            } else {
                unsplit[day] = total
            }
        }
        return LegacyDays(headline: headline.isEmpty ? nil : headline,
                          reads: cache.isEmpty ? nil : cache,
                          unsplit: unsplit.isEmpty ? nil : unsplit)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(providerID, forKey: .providerID)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(authStatus, forKey: .authStatus)
        try container.encode(quotaWindows, forKey: .quotaWindows)
        try container.encode(todayUsage, forKey: .todayUsage)
        try container.encode(weekUsage, forKey: .weekUsage)
        try container.encodeIfPresent(monthUsage, forKey: .monthUsage)
        try container.encodeIfPresent(lifetimeUsage, forKey: .lifetimeUsage)
        try container.encodeIfPresent(costUsage, forKey: .costUsage)
        try container.encode(warnings, forKey: .warnings)
        if encoder.userInfo[.ignoringSyncTime] as? Bool != true {
            try container.encodeIfPresent(lastSyncedAt, forKey: .lastSyncedAt)
        }
        try container.encodeSortedDates(dailyTotals, forKey: .dailyTotals)
        try container.encodeSortedDates(hourlyTotals, forKey: .hourlyTotals)
        try container.encodeSortedDates(dailyModelUsage, forKey: .dailyModelUsage)
        try container.encodeIfPresent(accounts, forKey: .accounts)
        try container.encodeIfPresent(headlineAccountID, forKey: .headlineAccountID)
        try container.encodeSortedDates(dailyCacheReadTotals, forKey: .dailyCacheReadTotals)
        try container.encodeSortedDates(dailyAllKindTotals, forKey: .dailyAllKindTotals)
        try container.encode(true, forKey: .headlineExcludesCacheReads)
    }
}

extension ProviderAccountUsage: Codable {
    private enum CodingKeys: String, CodingKey {
        case id
        case accountID
        case selector
        case label
        case quotaWindows
        case todayUsage
        case dailyTotals
        case headlineExcludesCacheReads
        case configDirectories
        case unreadableDirectories
        case quotaStatus
        case quotaStatusDetail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        accountID = try container.decodeIfPresent(String.self, forKey: .accountID)
        selector = try container.decodeIfPresent(AccountSelector.self, forKey: .selector)
        label = try container.decode(String.self, forKey: .label)
        quotaWindows = try container.decode([QuotaWindow].self, forKey: .quotaWindows)
        todayUsage = try container.decode(TokenUsage.self, forKey: .todayUsage)
        // The three below arrived with per-account history; snapshots written before it
        // simply lack the keys, so they decode as "no series, no directories known"
        // rather than failing the whole cache.
        let marked = try container.decodeIfPresent(Bool.self, forKey: .headlineExcludesCacheReads) == true
        dailyTotals = marked ? try container.decodeIfPresent([Date: Int].self, forKey: .dailyTotals) : nil
        configDirectories = try container.decodeIfPresent([String].self, forKey: .configDirectories) ?? []
        unreadableDirectories = try container.decodeIfPresent([String].self, forKey: .unreadableDirectories) ?? []
        quotaStatus = try container.decodeIfPresent(AccountQuotaStatus.self, forKey: .quotaStatus) ?? .unknown
        quotaStatusDetail = try container.decodeIfPresent(String.self, forKey: .quotaStatusDetail)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(accountID, forKey: .accountID)
        try container.encodeIfPresent(selector, forKey: .selector)
        try container.encode(label, forKey: .label)
        try container.encode(quotaWindows, forKey: .quotaWindows)
        try container.encode(todayUsage, forKey: .todayUsage)
        try container.encodeSortedDates(dailyTotals, forKey: .dailyTotals)
        try container.encode(true, forKey: .headlineExcludesCacheReads)
        if !configDirectories.isEmpty {
            try container.encode(configDirectories, forKey: .configDirectories)
        }
        if !unreadableDirectories.isEmpty {
            try container.encode(unreadableDirectories, forKey: .unreadableDirectories)
        }
        try container.encode(quotaStatus, forKey: .quotaStatus)
        try container.encodeIfPresent(quotaStatusDetail, forKey: .quotaStatusDetail)
    }
}

extension TokenUsage: Codable {
    private enum CodingKeys: String, CodingKey {
        case inputTokens
        case outputTokens
        case cacheReadTokens
        case cacheCreationTokens
        case cacheCreation1hTokens
        case reasoningTokens
        case confidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputTokens = try container.decodeIfPresent(Int.self, forKey: .inputTokens)
        outputTokens = try container.decodeIfPresent(Int.self, forKey: .outputTokens)
        cacheReadTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadTokens)
        cacheCreationTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreationTokens)
        cacheCreation1hTokens = try container.decodeIfPresent(Int.self, forKey: .cacheCreation1hTokens)
        reasoningTokens = try container.decodeIfPresent(Int.self, forKey: .reasoningTokens)
        confidence = try container.decode(MetricConfidence.self, forKey: .confidence)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(inputTokens, forKey: .inputTokens)
        try container.encodeIfPresent(outputTokens, forKey: .outputTokens)
        try container.encodeIfPresent(cacheReadTokens, forKey: .cacheReadTokens)
        try container.encodeIfPresent(cacheCreationTokens, forKey: .cacheCreationTokens)
        try container.encodeIfPresent(cacheCreation1hTokens, forKey: .cacheCreation1hTokens)
        try container.encodeIfPresent(reasoningTokens, forKey: .reasoningTokens)
        try container.encode(confidence, forKey: .confidence)
    }
}

extension CostUsage: Codable {
    private enum CodingKeys: String, CodingKey {
        case amount
        case currency
        case confidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        amount = try container.decodeIfPresent(Double.self, forKey: .amount)
        currency = try container.decodeIfPresent(String.self, forKey: .currency)
        confidence = try container.decode(MetricConfidence.self, forKey: .confidence)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(amount, forKey: .amount)
        try container.encodeIfPresent(currency, forKey: .currency)
        try container.encode(confidence, forKey: .confidence)
    }
}

extension QuotaWindow: Codable {
    private enum CodingKeys: String, CodingKey {
        case providerID
        case type
        case used
        case limit
        case remaining
        case resetAt
        case confidence
        case source
        case label
        case bucketKey
        case observedAt
        case windowDuration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        providerID = try container.decode(ProviderID.self, forKey: .providerID)
        type = try container.decode(QuotaWindowType.self, forKey: .type)
        used = try container.decodeIfPresent(Double.self, forKey: .used)
        limit = try container.decodeIfPresent(Double.self, forKey: .limit)
        remaining = try container.decodeIfPresent(Double.self, forKey: .remaining)
        resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        confidence = try container.decode(MetricConfidence.self, forKey: .confidence)
        source = try container.decode(String.self, forKey: .source)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        bucketKey = try container.decodeIfPresent(String.self, forKey: .bucketKey)
        // Absent in caches written before this field existed — decodes as nil, which the
        // routing gate treats as "unknown age", not "stale". Old cache files stay readable.
        observedAt = try container.decodeIfPresent(Date.self, forKey: .observedAt)
        windowDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .windowDuration)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(providerID, forKey: .providerID)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(used, forKey: .used)
        try container.encodeIfPresent(limit, forKey: .limit)
        try container.encodeIfPresent(remaining, forKey: .remaining)
        try container.encodeIfPresent(resetAt, forKey: .resetAt)
        try container.encode(confidence, forKey: .confidence)
        try container.encode(source, forKey: .source)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encodeIfPresent(bucketKey, forKey: .bucketKey)
        // A repeated observation updates in-memory freshness, but alone is not new stored content.
        if encoder.userInfo[.ignoringSyncTime] as? Bool != true {
            try container.encodeIfPresent(observedAt, forKey: .observedAt)
        }
        try container.encodeIfPresent(windowDuration, forKey: .windowDuration)
    }
}

extension ProviderWarning: Codable {
    private enum CodingKeys: String, CodingKey {
        case message
        case level
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(String.self, forKey: .message)
        level = try container.decode(Level.self, forKey: .level)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(message, forKey: .message)
        try container.encode(level, forKey: .level)
    }
}

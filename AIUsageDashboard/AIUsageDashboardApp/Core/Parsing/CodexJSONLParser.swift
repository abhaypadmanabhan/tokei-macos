// Tier handling adapted from T3 Code: codexUsage.ts (MIT; THIRD_PARTY_NOTICES.md).
import CryptoKit
import Foundation

public actor CodexJSONLParser {
    struct FileUsage: Sendable {
        let path: String
        let firstEventAt: Date?
        let lastEventAt: Date?
        let lifetime: TokenUsage
        let dailyUsage: [Date: TokenUsage]
        let dailyReportedTotals: [Date: Int]
        let dailyTotals: [Date: Int]
        let hourlyTotals: [Date: Int]
    }

    public struct AggregateUsage: Sendable {
        public let today: TokenUsage
        public let week: TokenUsage
        public let month: TokenUsage
        public let lifetime: TokenUsage
        /// Raw token components keyed by the parser calendar's start of day.
        /// Codex identity attribution consumes these dated totals instead of a
        /// date-relative `today` snapshot so midnight cannot move old usage.
        public let dailyUsage: [Date: TokenUsage]
        public let dailyModelUsage: [Date: [String: TokenUsage]]
        public let lifetimeModelUsage: [String: TokenUsage]
        let dailyReportedTotals: [Date: Int]
        public let dailyTotals: [Date: Int]
        public let todayStart: Date
        public let hourlyTotals: [Date: Int]?
        public let quotaWindows: [QuotaWindow]
        public let deltaReportedTotalTokens: Int
        public let finalReportedTotalTokens: Int
        public let warnings: [ProviderWarning]
        let files: [FileUsage]
    }

    var calendar: Calendar
    private var cacheCalendarIdentity: ParseCacheCalendarIdentity
    let now: () -> Date

    /// Caches per-file aggregates so unchanged logs are not re-parsed on every sync.
    /// Each entry retains additive usage plus the per-file latest-wins values needed
    /// to reconstruct the global result.
    var fileCache: [String: FileCacheEntry] = [:]
    let cacheURL: URL?
    var loadedPersistentCache = false
    var cacheDiscardedForUpgrade = false
    private let upgradeState: ParseCacheUpgradeState?
    var lastFailedPersistAt: Date?
    private var fileReadCount = 0
    private var metadataReadCount = 0
    private var compressedDecoderSeconds: TimeInterval = 0
    private var calendarEpoch = UUID()

    public init(
        calendar: Calendar = .current, now: @escaping () -> Date = Date.init,
        cacheURL: URL? = nil, upgradeState: ParseCacheUpgradeState? = nil
    ) {
        self.calendar = calendar
        self.cacheCalendarIdentity = ParseCacheCalendarIdentity(calendar)
        self.now = now
        self.cacheURL = cacheURL
        self.upgradeState = upgradeState
    }

    public func parse(logSources: [LogSource]) async -> AggregateUsage {
        updateCalendar(calendar)
        loadPersistentCacheIfNeeded()
        if cacheDiscardedForUpgrade {
            cacheDiscardedForUpgrade = false
            let state = upgradeState
            await MainActor.run { (state ?? .shared).begin() }
        }
        let epoch = calendarEpoch
        var cacheChanged = false
        var cacheWriteAllowed = true
        var warnings: [ProviderWarning] = []
        let referenceDate = now()
        var dailyModelUsage: [Date: [String: TokenUsage]] = [:]
        var lifetimeModelUsage: [String: TokenUsage] = [:]
        var windows = UsageWindows(calendar: calendar, referenceDate: referenceDate)
        var dailyUsage: [Date: TokenUsage] = [:]
        var hourlyTotals: [Date: Int] = [:]
        var latestRateLimits: CodexRateLimitSnapshot?
        var deltaReportedTotalTokens = 0
        var finalTotalsBySession: [String: CodexSessionFinalTotal] = [:]
        var arithmeticOverflowed = false
        var files: [FileUsage] = []

        for source in CodexRolloutFiles.preferringPlain(logSources) {
            let path = source.url.path
            do {
                let entry: FileCacheEntry
                if let cached = unchangedDiscoveryEntry(for: source) {
                    entry = cached
                } else {
                    let lookup = try await cachedOrReadEntry(source: source)
                    entry = lookup.entry
                    // Never repopulate calendar buckets with an older parse epoch.
                    guard epoch == calendarEpoch else { return await parse(logSources: logSources) }
                    store(lookup, for: path, cacheChanged: &cacheChanged)
                }
                cacheWriteAllowed = cacheWriteAllowed && entry.cacheable && entry.failureWarning == nil
                apply(
                    entry.aggregate, to: &windows, dailyUsage: &dailyUsage,
                    hourlyTotals: &hourlyTotals, latestRateLimits: &latestRateLimits,
                    deltaReportedTotalTokens: &deltaReportedTotalTokens,
                    finalTotalsBySession: &finalTotalsBySession, arithmeticOverflowed: &arithmeticOverflowed
                )
                files.append(fileUsage(path: path, aggregate: entry.aggregate))
                if let warning = entry.failureWarning { warnings.append(warning) }
                if entry.malformedCount > 0 {
                    warnings.append(malformedWarning(count: entry.malformedCount, url: source.url))
                }
            } catch {
                cacheWriteAllowed = false
                warnings.append(ProviderWarning(
                    message: "Failed to parse \(source.url.lastPathComponent)",
                    level: .warning
                ))
            }
        }

        // Evict cache entries for files no longer present so the cache can't grow
        // unbounded — Codex creates a new per-session log file continually, and a
        // long-running menu-bar app would otherwise retain every one ever seen.
        //
        // CodexProvider parses one account slice at a time. Retain entries outside this
        // slice while their files still exist, or alternating accounts evict and re-read
        // each other's cache on every refresh. This mirrors Claude's multi-root fix.
        // The cross-file dedup ordering bug the Claude fix then exposed does not apply:
        // Codex aggregates per session file with no shared dedupe-key set.
        let activePaths = Set(logSources.map(\.url.path))
        let previousCount = fileCache.count
        fileCache = fileCache.filter { path, _ in
            activePaths.contains(path) || FileManager.default.fileExists(atPath: path)
        }
        await CodexCompressedLogCache.shared.prune()
        guard epoch == calendarEpoch else { return await parse(logSources: logSources) }
        if cacheWriteAllowed, !Task.isCancelled, cacheChanged || previousCount != fileCache.count {
            persistCache()
        }

        collectModelUsage(
            from: files,
            daily: &dailyModelUsage,
            lifetime: &lifetimeModelUsage,
            overflowed: &arithmeticOverflowed
        )
        let finalReportedTotalTokens = TokenArithmetic.sum(
            finalTotalsBySession.values.map(\.totalTokens),
            overflowed: &arithmeticOverflowed
        )
        if arithmeticOverflowed || windows.arithmeticOverflowed {
            warnings.append(arithmeticOverflowWarning())
        }
        let snapshot = windows.snapshot()
        return AggregateUsage(
            today: snapshot.today,
            week: snapshot.week,
            month: snapshot.month,
            lifetime: snapshot.lifetime,
            dailyUsage: dailyUsage,
            dailyModelUsage: UsageAggregation.recentModelUsage(dailyModelUsage, calendar: calendar, now: referenceDate),
            lifetimeModelUsage: lifetimeModelUsage,
            dailyReportedTotals: UsageAggregation.merge(
                files.map { $0.dailyReportedTotals.filter { $0.key < windows.nextDayStartDate } }
            ) ?? [:],
            dailyTotals: snapshot.dailyTotals,
            todayStart: calendar.startOfDay(for: referenceDate),
            hourlyTotals: hourlyTotals.isEmpty ? nil : hourlyTotals,
            quotaWindows: quotaWindows(from: latestRateLimits, referenceDate: referenceDate),
            deltaReportedTotalTokens: deltaReportedTotalTokens,
            finalReportedTotalTokens: finalReportedTotalTokens,
            warnings: warnings,
            files: files
        )
    }

    // MARK: - Caching

    private func store(
        _ lookup: (entry: FileCacheEntry, changed: Bool), for path: String, cacheChanged: inout Bool
    ) {
        guard lookup.changed else { return }
        fileCache[path] = lookup.entry.cacheable ? lookup.entry : nil
        cacheChanged = true
    }

    /// Discovery provides all three fields or the existing metadata path remains authoritative.
    private func unchangedDiscoveryEntry(for source: LogSource) -> FileCacheEntry? {
        guard !CodexRolloutFiles.isCompressed(source.url),
              let size = source.fileSize, let modified = source.lastModified,
              let identifier = source.fileIdentifier, let cached = fileCache[source.url.path],
              cached.byteOffset == size, cached.modificationDate == modified,
              cached.discoveryIdentifier == identifier else { return nil }
        return cached
    }

    private func cachedOrReadEntry(source: LogSource) async throws -> (entry: FileCacheEntry, changed: Bool) {
        let metadata = fileMetadata(of: source.url)
        let modified = CodexRolloutFiles.isCompressed(source.url)
            ? metadata.modificationDate : (source.lastModified ?? metadata.modificationDate)
        if var cached = fileCache[source.url.path], cached.modificationDate == modified,
           cached.byteOffset == metadata.size, cached.fileIdentifier == metadata.identifier,
           cached.device == metadata.device {
            // Older schema-4 entries lack discovery identity; persist it once after a stat hit.
            if !CodexRolloutFiles.isCompressed(source.url), source.fileSize == metadata.size,
               source.lastModified == metadata.modificationDate, let identifier = source.fileIdentifier,
               cached.discoveryIdentifier != identifier {
                cached.discoveryIdentifier = identifier
                return (cached, true)
            }
            return (cached, false)
        }
        return (try await readEntry(source: source, metadata: metadata, modified: modified), true)
    }

    private func readEntry(source: LogSource, metadata: FileMetadata, modified: Date?) async throws -> FileCacheEntry {
        if CodexRolloutFiles.isCompressed(source.url) {
            return await readCompressedEntry(source: source, metadata: metadata)
        }
        let cached = fileCache[source.url.path]
        let previous: FileCacheEntry?
        if let cached, let cachedDate = cached.modificationDate, let modified,
           modified >= cachedDate, cached.byteOffset < metadata.size, cached.byteOffset > 0,
           cached.fileIdentifier == metadata.identifier,
           cached.device == metadata.device,
           try continuityTail(at: source.url, endingAt: cached.byteOffset) == cached.continuityTail {
            previous = cached
        } else { previous = nil }
        var delta = FileAggregate.empty
        if let previous {
            delta.lastCumulativeUsageBySession = previous.aggregate.lastCumulativeUsageBySession
            delta.currentModel = previous.aggregate.currentModel
            delta.currentTier = previous.aggregate.currentTier
        }
        fileReadCount += 1
        let result = try await parseFile(
            at: source.url, startingAtByte: previous?.byteOffset ?? 0,
            startingInOversizedRecord: previous?.discardingOversizedRecord ?? false
        ) { record in
            accumulate(into: &delta, record: record, sessionKey: source.sessionID ?? source.url.path)
        }
        var aggregate = previous?.aggregate ?? .empty
        merge(delta, into: &aggregate)
        var entry = FileCacheEntry(
            modificationDate: modified, byteOffset: result.finalOffset, fileIdentifier: metadata.identifier,
            continuityTail: try continuityTail(at: source.url, endingAt: result.finalOffset),
            aggregate: aggregate, malformedCount: (previous?.malformedCount ?? 0) + result.malformedCount,
            discardingOversizedRecord: result.discardingOversizedRecord, device: metadata.device
        )
        // URL resource identifiers are opaque: do not decode them as inode/device.
        // Only retain discovery's identity when its size and date match this read.
        if source.fileSize == metadata.size, source.lastModified == metadata.modificationDate {
            entry.discoveryIdentifier = source.fileIdentifier
        }
        return entry
    }

    private func readCompressedEntry(source: LogSource, metadata: FileMetadata) async -> FileCacheEntry {
        var entry = FileCacheEntry(modificationDate: metadata.modificationDate, byteOffset: metadata.size,
                                   fileIdentifier: metadata.identifier, continuityTail: Data(), aggregate: .empty,
                                   malformedCount: 0, discardingOversizedRecord: false, device: metadata.device)
        guard let fingerprint = CodexCompressedLogCache.Fingerprint(
            size: metadata.size, modified: metadata.modificationDate,
            inode: metadata.identifier, device: metadata.device
        ) else {
            entry.failureWarning = compressedWarning(source.url, reason: "File fingerprint unavailable")
            entry.cacheable = false
            return entry
        }
        let lookup = await CodexCompressedLogCache.shared.read(source.url, fingerprint: fingerprint) { data in
            self.classifyLine(data)
        }
        entry.cacheable = lookup.cacheable
        if lookup.readFromDisk { fileReadCount += 1 }
        switch lookup.outcome {
        case .decoded(let decoded):
            let sessionKey = source.sessionID ?? source.url.path
            for (key, bucket) in decoded.summary.buckets {
                let record = CodexUsageRecord(
                    timestamp: key.timestamp, contributesUsage: true, deltaUsage: bucket.usage,
                    deltaReportedTotalTokens: bucket.reportedTotal, cumulativeReportedTotalTokens: nil,
                    cumulativeUsageSignature: nil, rateLimits: nil, model: key.model, tier: key.tier
                )
                accumulate(into: &entry.aggregate, record: record, sessionKey: sessionKey)
            }
            entry.aggregate.currentModel = decoded.summary.currentModel
            entry.aggregate.currentTier = decoded.summary.currentTier
            entry.aggregate.lastCumulativeUsageBySession[sessionKey] = decoded.summary.lastCumulativeUsage
            entry.aggregate.finalTotalsBySession[sessionKey] = decoded.summary.finalTotal
            entry.aggregate.latestRateLimits = decoded.summary.latestRateLimits
            entry.aggregate.arithmeticOverflowed = entry.aggregate.arithmeticOverflowed
                || decoded.summary.arithmeticOverflowed
            entry.aggregate.firstEventAt = decoded.firstEventAt
            entry.aggregate.lastEventAt = decoded.lastEventAt
            entry.malformedCount = decoded.malformedCount
            if lookup.readFromDisk { compressedDecoderSeconds += decoded.decoderSeconds }
        case .failed(let reason): entry.failureWarning = compressedWarning(source.url, reason: reason)
        }
        return entry
    }

    private func compressedWarning(_ url: URL, reason: String) -> ProviderWarning {
        ProviderWarning(message: "Skipped compressed Codex rollout \(url.lastPathComponent): \(reason)", level: .info)
    }

    struct FileCacheEntry: Codable, Sendable {
        var modificationDate: Date?
        var byteOffset: UInt64
        var fileIdentifier: UInt64?
        var continuityTail: Data
        var aggregate: FileAggregate
        var malformedCount: Int
        var discardingOversizedRecord: Bool
        var device: UInt64?
        var discoveryIdentifier: Data?
        var failureWarning: ProviderWarning?
        var cacheable = true
    }

    private func continuityTail(at url: URL, endingAt byteOffset: UInt64) throws -> Data {
        let tailLength = min(byteOffset, 4 * 1024)
        guard tailLength > 0 else { return Data() }

        let fileHandle = try FileHandle(forReadingFrom: url)
        defer { fileHandle.closeFile() }
        try fileHandle.seek(toOffset: byteOffset - tailLength)
        return Data(SHA256.hash(data: try fileHandle.read(upToCount: Int(tailLength)) ?? Data()))
    }

    struct FileAggregate: Codable, Sendable {
        var lifetime: TokenUsage
        var dailyUsage: [Date: TokenUsage]
        var dailyModelUsage: [Date: [String: TokenUsage]]
        var lifetimeModelUsage: [String: TokenUsage]
        var currentTier = ""
        var currentModel: String
        var dailyReportedTotals: [Date: Int]
        var hourlyTotals: [Date: Int]
        var deltaReportedTotalTokens: Int
        var finalTotalsBySession: [String: CodexSessionFinalTotal]
        var latestRateLimits: CodexRateLimitSnapshot?
        var lastCumulativeUsageBySession: [String: CodexCumulativeUsageSignature]
        var firstEventAt: Date?
        var lastEventAt: Date?
        var arithmeticOverflowed: Bool

        static var empty: FileAggregate {
            FileAggregate(
                lifetime: TokenUsage(confidence: .localParsed),
                dailyUsage: [:],
                dailyModelUsage: [:],
                lifetimeModelUsage: [:],
                currentModel: "unknown",
                dailyReportedTotals: [:],
                hourlyTotals: [:],
                deltaReportedTotalTokens: 0,
                finalTotalsBySession: [:],
                latestRateLimits: nil,
                lastCumulativeUsageBySession: [:],
                firstEventAt: nil,
                lastEventAt: nil,
                arithmeticOverflowed: false
            )
        }
    }

    private func accumulate(
        into aggregate: inout FileAggregate,
        record: CodexUsageRecord,
        sessionKey: String
    ) {
        if let timestamp = record.timestamp {
            aggregate.firstEventAt = min(aggregate.firstEventAt ?? timestamp, timestamp)
            aggregate.lastEventAt = max(aggregate.lastEventAt ?? timestamp, timestamp)
        }
        if let model = record.model {
            aggregate.currentModel = model.isEmpty ? "unknown" : model
        }
        if let tier = record.tier { aggregate.currentTier = tier }
        guard record.contributesUsage else { return }

        let repeatsCumulativeUsage: Bool
        if let signature = record.cumulativeUsageSignature {
            repeatsCumulativeUsage = aggregate.lastCumulativeUsageBySession[sessionKey] == signature
            aggregate.lastCumulativeUsageBySession[sessionKey] = signature
        } else {
            repeatsCumulativeUsage = false
        }
        let deltaUsage = repeatsCumulativeUsage
            ? UsageWindows.emptyUsage(.localParsed)
            : record.deltaUsage
        let deltaReportedTotalTokens = repeatsCumulativeUsage ? 0 : record.deltaReportedTotalTokens

        aggregate.lifetime = aggregate.lifetime.merging(
            deltaUsage,
            overflowed: &aggregate.arithmeticOverflowed
        )
        aggregate.deltaReportedTotalTokens = TokenArithmetic.adding(
            aggregate.deltaReportedTotalTokens,
            deltaReportedTotalTokens,
            overflowed: &aggregate.arithmeticOverflowed
        )

        recordLatestSnapshots(into: &aggregate, from: record, sessionKey: sessionKey)

        accumulateLifetimeModelUsage(deltaUsage, into: &aggregate)
        guard let timestamp = record.timestamp else { return }
        let day = calendar.startOfDay(for: timestamp)
        aggregate.dailyUsage[day] = (
            aggregate.dailyUsage[day] ?? UsageWindows.emptyUsage(.localParsed)
        ).merging(deltaUsage, overflowed: &aggregate.arithmeticOverflowed)
        accumulateModelUsage(deltaUsage, day: day, into: &aggregate)
        let headline = deltaUsage.totalTokens ?? 0
        accumulateTotals(reported: deltaReportedTotalTokens, headline: headline, timestamp: timestamp, into: &aggregate)
    }

    /// Retain Codex's all-kind diagnostic for goal and cost coverage. Charts use components.
    private func accumulateTotals(
        reported: Int,
        headline: Int,
        timestamp: Date,
        into aggregate: inout FileAggregate
    ) {
        let day = calendar.startOfDay(for: timestamp)
        aggregate.dailyReportedTotals[day] = TokenArithmetic.adding(
            aggregate.dailyReportedTotals[day, default: 0],
            reported,
            overflowed: &aggregate.arithmeticOverflowed
        )

        guard headline > 0,
              let hour = UsageWindows.hourStart(for: timestamp, calendar: calendar) else { return }
        aggregate.hourlyTotals[hour] = TokenArithmetic.adding(
            aggregate.hourlyTotals[hour, default: 0],
            headline,
            overflowed: &aggregate.arithmeticOverflowed
        )
    }

    private func accumulateLifetimeModelUsage(_ usage: TokenUsage, into aggregate: inout FileAggregate) {
        guard (usage.allTokensIncludingCacheReads ?? 0) > 0 else { return }
        let model = aggregate.currentModel + aggregate.currentTier
        aggregate.lifetimeModelUsage[model] = (
            aggregate.lifetimeModelUsage[model] ?? UsageWindows.emptyUsage(.localParsed)
        ).merging(usage, overflowed: &aggregate.arithmeticOverflowed)
    }

    private func accumulateModelUsage(_ usage: TokenUsage, day: Date, into aggregate: inout FileAggregate) {
        guard (usage.allTokensIncludingCacheReads ?? 0) > 0 else { return }
        let model = aggregate.currentModel + aggregate.currentTier
        let previous = aggregate.dailyModelUsage[day]?[model] ?? UsageWindows.emptyUsage(.localParsed)
        aggregate.dailyModelUsage[day, default: [:]][model] = previous.merging(
            usage, overflowed: &aggregate.arithmeticOverflowed
        )
    }

    private func recordLatestSnapshots(
        into aggregate: inout FileAggregate,
        from record: CodexUsageRecord,
        sessionKey: String
    ) {
        if let cumulativeTotal = record.cumulativeReportedTotalTokens {
            let current = aggregate.finalTotalsBySession[sessionKey]
            if current == nil || record.isNewerThan(current!) {
                aggregate.finalTotalsBySession[sessionKey] = CodexSessionFinalTotal(
                    timestamp: record.timestamp,
                    totalTokens: cumulativeTotal
                )
            }
        }
        if let rateLimits = record.rateLimits,
           aggregate.latestRateLimits == nil
            || rateLimits.timestamp > aggregate.latestRateLimits!.timestamp {
            aggregate.latestRateLimits = rateLimits
        }
    }

    private func merge(_ incremental: FileAggregate, into aggregate: inout FileAggregate) {
        aggregate.lifetime = aggregate.lifetime.merging(
            incremental.lifetime,
            overflowed: &aggregate.arithmeticOverflowed
        )
        for (day, usage) in incremental.dailyUsage {
            aggregate.dailyUsage[day] = (
                aggregate.dailyUsage[day] ?? UsageWindows.emptyUsage(.localParsed)
            ).merging(usage, overflowed: &aggregate.arithmeticOverflowed)
        }
        mergeModelUsage(incremental, into: &aggregate)
        for (day, total) in incremental.dailyReportedTotals {
            aggregate.dailyReportedTotals[day] = TokenArithmetic.adding(
                aggregate.dailyReportedTotals[day, default: 0],
                total,
                overflowed: &aggregate.arithmeticOverflowed
            )
        }
        for (hour, total) in incremental.hourlyTotals {
            aggregate.hourlyTotals[hour] = TokenArithmetic.adding(
                aggregate.hourlyTotals[hour, default: 0],
                total,
                overflowed: &aggregate.arithmeticOverflowed
            )
        }
        aggregate.deltaReportedTotalTokens = TokenArithmetic.adding(
            aggregate.deltaReportedTotalTokens,
            incremental.deltaReportedTotalTokens,
            overflowed: &aggregate.arithmeticOverflowed
        )

        for (sessionKey, candidate) in incremental.finalTotalsBySession {
            let current = aggregate.finalTotalsBySession[sessionKey]
            if current == nil || candidate.isNewerThan(current!) {
                aggregate.finalTotalsBySession[sessionKey] = candidate
            }
        }
        if let candidate = incremental.latestRateLimits,
           aggregate.latestRateLimits == nil
            || candidate.timestamp > aggregate.latestRateLimits!.timestamp {
            aggregate.latestRateLimits = candidate
        }
        for (sessionKey, signature) in incremental.lastCumulativeUsageBySession {
            aggregate.lastCumulativeUsageBySession[sessionKey] = signature
        }
        if let firstEventAt = incremental.firstEventAt {
            aggregate.firstEventAt = min(aggregate.firstEventAt ?? firstEventAt, firstEventAt)
        }
        if let lastEventAt = incremental.lastEventAt {
            aggregate.lastEventAt = max(aggregate.lastEventAt ?? lastEventAt, lastEventAt)
        }
    }

    private func collectModelUsage(
        from files: [FileUsage],
        daily: inout [Date: [String: TokenUsage]],
        lifetime: inout [String: TokenUsage],
        overflowed: inout Bool
    ) {
        for file in files {
            guard let aggregate = fileCache[file.path]?.aggregate else { continue }
            mergeModels(aggregate.dailyModelUsage, into: &daily, overflowed: &overflowed)
            for (model, usage) in aggregate.lifetimeModelUsage {
                lifetime[model] = (lifetime[model] ?? UsageWindows.emptyUsage(.localParsed))
                    .merging(usage, overflowed: &overflowed)
            }
        }
    }

    private func mergeModelUsage(_ incremental: FileAggregate, into aggregate: inout FileAggregate) {
        aggregate.arithmeticOverflowed = aggregate.arithmeticOverflowed || incremental.arithmeticOverflowed
        mergeModels(
            incremental.dailyModelUsage,
            into: &aggregate.dailyModelUsage,
            overflowed: &aggregate.arithmeticOverflowed
        )
        for (model, usage) in incremental.lifetimeModelUsage {
            aggregate.lifetimeModelUsage[model] = (
                aggregate.lifetimeModelUsage[model] ?? UsageWindows.emptyUsage(.localParsed)
            ).merging(usage, overflowed: &aggregate.arithmeticOverflowed)
        }
        aggregate.currentModel = incremental.currentModel
        aggregate.currentTier = incremental.currentTier
    }

    private func mergeModels(
        _ source: [Date: [String: TokenUsage]],
        into target: inout [Date: [String: TokenUsage]],
        overflowed: inout Bool
    ) {
        for (day, models) in source {
            for (model, usage) in models {
                let previous = target[day]?[model] ?? UsageWindows.emptyUsage(.localParsed)
                target[day, default: [:]][model] = previous.merging(usage, overflowed: &overflowed)
            }
        }
    }

    private func fileUsage(path: String, aggregate: FileAggregate) -> FileUsage {
        FileUsage(
            path: path,
            firstEventAt: aggregate.firstEventAt,
            lastEventAt: aggregate.lastEventAt,
            lifetime: aggregate.lifetime,
            dailyUsage: aggregate.dailyUsage,
            dailyReportedTotals: aggregate.dailyReportedTotals,
            dailyTotals: aggregate.dailyUsage.mapValues { $0.totalTokens ?? 0 },
            hourlyTotals: aggregate.hourlyTotals
        )
    }

    private func apply(
        _ aggregate: FileAggregate,
        to windows: inout UsageWindows,
        dailyUsage: inout [Date: TokenUsage],
        hourlyTotals: inout [Date: Int],
        latestRateLimits: inout CodexRateLimitSnapshot?,
        deltaReportedTotalTokens: inout Int,
        finalTotalsBySession: inout [String: CodexSessionFinalTotal],
        arithmeticOverflowed: inout Bool
    ) {
        arithmeticOverflowed = arithmeticOverflowed || aggregate.arithmeticOverflowed
        windows.accumulate(aggregate.lifetime, timestamp: nil, dailyTotal: 0)
        for (day, usage) in aggregate.dailyUsage {
            dailyUsage[day] = (
                dailyUsage[day] ?? UsageWindows.emptyUsage(usage.confidence)
            ).merging(usage, overflowed: &arithmeticOverflowed)
            windows.accumulate(
                usage,
                timestamp: day,
                dailyTotal: usage.totalTokens ?? 0,
                includeInLifetime: false
            )
        }
        for (hour, total) in aggregate.hourlyTotals {
            guard hour >= windows.hourlyStartDate else { continue }
            hourlyTotals[hour] = TokenArithmetic.adding(
                hourlyTotals[hour, default: 0],
                total,
                overflowed: &arithmeticOverflowed
            )
        }
        deltaReportedTotalTokens = TokenArithmetic.adding(
            deltaReportedTotalTokens,
            aggregate.deltaReportedTotalTokens,
            overflowed: &arithmeticOverflowed
        )

        for (sessionKey, candidate) in aggregate.finalTotalsBySession {
            let current = finalTotalsBySession[sessionKey]
            if current == nil || candidate.isNewerThan(current!) {
                finalTotalsBySession[sessionKey] = candidate
            }
        }
        if let candidate = aggregate.latestRateLimits,
           latestRateLimits == nil || candidate.timestamp > latestRateLimits!.timestamp {
            latestRateLimits = candidate
        }
    }

    private struct FileMetadata {
        let size: UInt64
        let identifier: UInt64?
        let device: UInt64?
        let modificationDate: Date?
    }

    private func fileMetadata(of url: URL) -> FileMetadata {
        metadataReadCount += 1
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return FileMetadata(size: 0, identifier: nil, device: nil, modificationDate: nil)
        }
        let identifier = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return FileMetadata(
            size: size.uint64Value,
            identifier: identifier,
            device: (attributes[.systemNumber] as? NSNumber)?.uint64Value,
            modificationDate: attributes[.modificationDate] as? Date
        )
    }

    private func malformedWarning(count: Int, url: URL) -> ProviderWarning {
        ProviderWarning(
            message: "\(url.lastPathComponent): \(count) malformed line(s) skipped",
            level: .warning
        )
    }

    private func arithmeticOverflowWarning() -> ProviderWarning {
        ProviderWarning(
            message: "Codex token totals exceeded the supported integer range and were clamped.",
            level: .warning
        )
    }

    /// Rebuild cached day/hour buckets after a timezone or calendar-rule change.
    public func updateCalendar(_ calendar: Calendar) {
        let identity = ParseCacheCalendarIdentity(calendar)
        guard cacheCalendarIdentity != identity else { return }
        self.calendar = calendar
        cacheCalendarIdentity = identity
        calendarEpoch = UUID()
        fileCache.removeAll(keepingCapacity: true)
    }

    func compressedDecodeSecondsForTesting() -> TimeInterval { compressedDecoderSeconds }

    func metadataReadCountForTesting() -> Int { metadataReadCount }

    func fileReadCountForTesting() -> Int {
        fileReadCount
    }

}

enum CodexLineParseOutcome: Sendable {
    case usage(CodexUsageRecord)
    case skipped
    case malformed
}

struct CodexUsageRecord: Codable, Sendable {
    let timestamp: Date?
    let contributesUsage: Bool
    let deltaUsage: TokenUsage
    let deltaReportedTotalTokens: Int
    let cumulativeReportedTotalTokens: Int?
    let cumulativeUsageSignature: CodexCumulativeUsageSignature?
    let rateLimits: CodexRateLimitSnapshot?
    var model: String?
    var tier: String?

    func isNewerThan(_ finalTotal: CodexSessionFinalTotal) -> Bool {
        switch (timestamp, finalTotal.timestamp) {
        case let (lhs?, rhs?):
            return lhs >= rhs
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return true
        }
    }
}

struct CodexCumulativeUsageSignature: Codable, Sendable, Equatable {
    let inputTokens: Int?
    let outputTokens: Int?
    let cachedInputTokens: Int?
    let reasoningOutputTokens: Int?
    let totalTokens: Int?
}

struct CodexSessionFinalTotal: Codable, Sendable {
    let timestamp: Date?
    let totalTokens: Int

    func isNewerThan(_ other: CodexSessionFinalTotal) -> Bool {
        switch (timestamp, other.timestamp) {
        case let (lhs?, rhs?):
            return lhs >= rhs
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        case (nil, nil):
            return true
        }
    }
}

struct CodexRateLimitSnapshot: Codable, Sendable {
    let timestamp: Date
    let planType: String?
    let primary: CodexRateLimit?
    let secondary: CodexRateLimit?
    let spendControlIndividualLimit: CodexSpendControlLimit?
    let credits: CodexCreditsSnapshot?
    let rateLimitResetCredits: CodexResetBankSnapshot?
}

struct CodexRateLimit: Codable, Sendable {
    let usedPercent: Double?
    let windowMinutes: Int?
    let limitWindowSeconds: Int?
    let windowDurationMins: Int?
    let resetsAt: Date?
    let resetsInSeconds: Int?
}

struct CodexSpendControlLimit: Codable, Sendable {
    let limit: String?
    let used: String?
    let usedPercent: Double?
    let remainingPercent: Double?
    let resetsAt: Date?
}

struct CodexCreditsSnapshot: Codable, Sendable {
    let usedPercent: Double?
    let balance: Double?
    let limit: Double?
}

struct CodexResetBankSnapshot: Codable, Sendable {
    let available: Int?
    let count: Int?
}

private enum CodexWindowDuration {
    static let sessionSeconds = 18_000
    static let weeklySeconds = 604_800
    static let toleranceSeconds = 3_600
}

extension CodexJSONLParser {
    // Preserve the actor-isolated entry point while sharing stateless classification with the process cache.
    func parseLine(_ data: Data) -> CodexLineParseOutcome { classifyLine(data) }

    nonisolated func classifyLine(_ data: Data) -> CodexLineParseOutcome {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .malformed
        }

        let timestamp = JSONLDateParsing.parseTimestamp(from: json)

        guard json["type"] as? String == "event_msg",
              let payload = json["payload"] as? [String: Any],
              payload["type"] as? String == "token_count" else {
            let model = json["type"] as? String == "turn_context"
                ? (json["payload"] as? [String: Any])?["model"] as? String : nil
            let event = json["payload"] as? [String: Any]
            let settings = event?["thread_settings"] as? [String: Any]
            let tier: String? = json["type"] as? String == "event_msg"
                && event?["type"] as? String == "thread_settings_applied"
                ? Self.tierSuffix(settings?["service_tier"] as? String) : nil
            guard timestamp != nil || model != nil || tier != nil else { return .skipped }
            return .usage(CodexUsageRecord(
                timestamp: timestamp,
                contributesUsage: false,
                deltaUsage: UsageWindows.emptyUsage(.localParsed),
                deltaReportedTotalTokens: 0,
                cumulativeReportedTotalTokens: nil,
                cumulativeUsageSignature: nil,
                rateLimits: nil,
                model: model,
                tier: tier
            ))
        }

        guard let info = payload["info"] as? [String: Any],
              let lastUsage = info["last_token_usage"] as? [String: Any] else {
            return .malformed
        }

        guard let deltaUsage = tokenUsage(from: lastUsage) else { return .malformed }
        let deltaReportedValue = CheckedNumericConversion.optionalTokenCount(lastUsage["total_tokens"])
        guard deltaReportedValue.isValid else { return .malformed }
        // The reported total is raw (cached input included) and separate from the headline.
        let deltaReportedTotal = deltaReportedValue.value ?? deltaUsage.allTokensIncludingCacheReads ?? 0
        let cumulative = cumulativeUsageSignature(from: info)
        guard cumulative.isValid else { return .malformed }
        let cumulativeSignature = cumulative.value
        let cumulativeReportedTotal = cumulativeSignature?.totalTokens

        return .usage(CodexUsageRecord(
            timestamp: timestamp,
            contributesUsage: true,
            deltaUsage: deltaUsage,
            deltaReportedTotalTokens: deltaReportedTotal,
            cumulativeReportedTotalTokens: cumulativeReportedTotal,
            cumulativeUsageSignature: cumulativeSignature,
            rateLimits: rateLimits(from: payload["rate_limits"], timestamp: timestamp)
        ))
    }

    private static func tierSuffix(_ tier: String?) -> String {
        switch tier {
        case "priority", "fast": return "@priority"
        case "ultrafast": return "@ultrafast"
        default: return ""
        }
    }

    private nonisolated func cumulativeUsageSignature(
        from info: [String: Any]
    ) -> (isValid: Bool, value: CodexCumulativeUsageSignature?) {
        guard let usage = info["total_token_usage"] as? [String: Any] else {
            return (true, nil)
        }
        let input = CheckedNumericConversion.optionalTokenCount(usage["input_tokens"])
        let output = CheckedNumericConversion.optionalTokenCount(usage["output_tokens"])
        let cached = CheckedNumericConversion.optionalTokenCount(usage["cached_input_tokens"])
        let reasoning = CheckedNumericConversion.optionalTokenCount(usage["reasoning_output_tokens"])
        let total = CheckedNumericConversion.optionalTokenCount(usage["total_tokens"])
        guard input.isValid, output.isValid, cached.isValid, reasoning.isValid, total.isValid else {
            return (false, nil)
        }
        let signature = CodexCumulativeUsageSignature(
            inputTokens: input.value,
            outputTokens: output.value,
            cachedInputTokens: cached.value,
            reasoningOutputTokens: reasoning.value,
            totalTokens: total.value
        )
        let hasValue = signature.inputTokens != nil || signature.outputTokens != nil
            || signature.cachedInputTokens != nil || signature.reasoningOutputTokens != nil
            || signature.totalTokens != nil
        return (true, hasValue ? signature : nil)
    }

    private nonisolated func tokenUsage(from json: [String: Any]) -> TokenUsage? {
        guard let rawInput = CheckedNumericConversion.tokenCount(json["input_tokens"]),
              let rawOutput = CheckedNumericConversion.tokenCount(json["output_tokens"]),
              let cacheRead = CheckedNumericConversion.tokenCount(json["cached_input_tokens"]),
              let reasoning = CheckedNumericConversion.tokenCount(json["reasoning_output_tokens"]) else {
            return nil
        }

        var overflowed = false
        let input = max(0, TokenArithmetic.subtracting(rawInput, cacheRead, overflowed: &overflowed))
        let output = max(0, TokenArithmetic.subtracting(rawOutput, reasoning, overflowed: &overflowed))
        _ = TokenArithmetic.sum([input, output, cacheRead, reasoning], overflowed: &overflowed)
        guard !overflowed else { return nil }

        return TokenUsage(
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheCreationTokens: 0,
            reasoningTokens: reasoning,
            confidence: .localParsed
        )
    }

    private nonisolated func rateLimits(from value: Any?, timestamp: Date?) -> CodexRateLimitSnapshot? {
        guard let timestamp,
              let json = value as? [String: Any] else {
            return nil
        }

        let spendControl = json["spend_control"] as? [String: Any]
        return CodexRateLimitSnapshot(
            timestamp: timestamp,
            planType: json["plan_type"] as? String,
            primary: rateLimit(from: json["primary"], eventTimestamp: timestamp),
            secondary: rateLimit(from: json["secondary"], eventTimestamp: timestamp),
            spendControlIndividualLimit: spendControlLimit(from: spendControl?["individual_limit"]),
            credits: creditsSnapshot(from: json["credits"]),
            rateLimitResetCredits: resetBankSnapshot(from: json["rate_limit_reset_credits"])
        )
    }

    private nonisolated func rateLimit(from value: Any?, eventTimestamp: Date) -> CodexRateLimit? {
        guard let json = value as? [String: Any] else {
            return nil
        }
        let resetsInSeconds = intValue(json["resets_in_seconds"])
        let resetsAt = intValue(json["resets_at"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
            ?? resetsInSeconds.map { eventTimestamp.addingTimeInterval(TimeInterval($0)) }
        return CodexRateLimit(
            usedPercent: doubleValue(json["used_percent"]),
            windowMinutes: intValue(json["window_minutes"]),
            limitWindowSeconds: intValue(json["limit_window_seconds"]),
            windowDurationMins: intValue(json["window_duration_mins"]),
            resetsAt: resetsAt,
            resetsInSeconds: resetsInSeconds
        )
    }

    private nonisolated func spendControlLimit(from value: Any?) -> CodexSpendControlLimit? {
        guard let json = value as? [String: Any] else { return nil }
        return CodexSpendControlLimit(
            limit: json["limit"] as? String,
            used: json["used"] as? String,
            usedPercent: doubleValue(json["used_percent"]),
            remainingPercent: doubleValue(json["remaining_percent"]),
            resetsAt: intValue(json["reset_at"]).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private nonisolated func creditsSnapshot(from value: Any?) -> CodexCreditsSnapshot? {
        guard let json = value as? [String: Any] else { return nil }
        return CodexCreditsSnapshot(
            usedPercent: doubleValue(json["used_percent"]),
            balance: doubleValue(json["balance"]),
            limit: doubleValue(json["limit"])
        )
    }

    private nonisolated func resetBankSnapshot(from value: Any?) -> CodexResetBankSnapshot? {
        guard let json = value as? [String: Any] else { return nil }
        return CodexResetBankSnapshot(
            available: intValue(json["available"]),
            count: intValue(json["count"])
        )
    }

    private func windowDurationSeconds(for rateLimit: CodexRateLimit) -> Int? {
        if let seconds = rateLimit.limitWindowSeconds { return seconds }
        if let minutes = rateLimit.windowMinutes { return minutes * 60 }
        if let minutes = rateLimit.windowDurationMins { return minutes * 60 }
        return nil
    }

    private func quotaWindowType(
        for rateLimit: CodexRateLimit,
        positionalFallback: QuotaWindowType
    ) -> QuotaWindowType {
        guard let seconds = windowDurationSeconds(for: rateLimit) else {
            return positionalFallback
        }
        let sessionDistance = abs(seconds - CodexWindowDuration.sessionSeconds)
        let weeklyDistance = abs(seconds - CodexWindowDuration.weeklySeconds)
        if sessionDistance <= CodexWindowDuration.toleranceSeconds,
           sessionDistance <= weeklyDistance {
            return .session
        }
        if weeklyDistance <= CodexWindowDuration.toleranceSeconds {
            return .weekly
        }
        return positionalFallback
    }

    private func quotaWindows(
        from snapshot: CodexRateLimitSnapshot?,
        referenceDate: Date
    ) -> [QuotaWindow] {
        guard let snapshot else { return [] }
        let confidence: MetricConfidence = referenceDate.timeIntervalSince(snapshot.timestamp) > 86_400
            ? .estimated
            : .providerReported

        var windows: [QuotaWindow] = []
        var sessionWindow: QuotaWindow?
        var weeklyWindow: QuotaWindow?

        if let primary = snapshot.primary {
            let type = quotaWindowType(for: primary, positionalFallback: .session)
            let window = quotaWindow(
                type: type,
                rateLimit: primary,
                planType: snapshot.planType,
                confidence: confidence,
                observedAt: snapshot.timestamp
            )
            switch type {
            case .session: sessionWindow = window
            case .weekly: weeklyWindow = window
            default: windows.append(window)
            }
        }
        if let secondary = snapshot.secondary {
            let type = quotaWindowType(for: secondary, positionalFallback: .weekly)
            let window = quotaWindow(
                type: type,
                rateLimit: secondary,
                planType: snapshot.planType,
                confidence: confidence,
                observedAt: snapshot.timestamp
            )
            switch type {
            case .session where sessionWindow == nil: sessionWindow = window
            case .weekly where weeklyWindow == nil: weeklyWindow = window
            case .session: sessionWindow = window
            case .weekly: weeklyWindow = window
            default: windows.append(window)
            }
        }
        if let sessionWindow { windows.append(sessionWindow) }
        if let weeklyWindow { windows.append(weeklyWindow) }

        if let individualLimit = snapshot.spendControlIndividualLimit {
            windows.append(individualLimitWindow(
                from: individualLimit,
                planType: snapshot.planType,
                confidence: confidence,
                observedAt: snapshot.timestamp
            ))
        }
        if let credits = snapshot.credits {
            if let window = purchasableCreditsWindow(
                from: credits,
                planType: snapshot.planType,
                confidence: confidence,
                observedAt: snapshot.timestamp
            ) {
                windows.append(window)
            }
        }
        if let resetBank = snapshot.rateLimitResetCredits {
            if let window = resetBankWindow(
                from: resetBank,
                planType: snapshot.planType,
                confidence: confidence,
                observedAt: snapshot.timestamp
            ) {
                windows.append(window)
            }
        }
        return windows
    }

    private func quotaWindow(
        type: QuotaWindowType,
        rateLimit: CodexRateLimit,
        planType: String?,
        confidence: MetricConfidence,
        observedAt: Date
    ) -> QuotaWindow {
        QuotaWindow(
            providerID: .codex,
            type: type,
            used: rateLimit.usedPercent,
            limit: 100,
            remaining: rateLimit.usedPercent.map { 100 - $0 },
            resetAt: rateLimit.resetsAt,
            confidence: confidence,
            source: "Codex CLI rate_limits (\(sourcePlan(planType)), \(sourceWindowLabel(for: rateLimit, type: type)))",
            observedAt: observedAt
        )
    }

    private func individualLimitWindow(
        from limit: CodexSpendControlLimit,
        planType: String?,
        confidence: MetricConfidence,
        observedAt: Date
    ) -> QuotaWindow {
        QuotaWindow(
            providerID: .codex,
            type: .credits,
            used: limit.usedPercent,
            limit: 100,
            remaining: limit.remainingPercent,
            resetAt: limit.resetsAt,
            confidence: confidence,
            source: "Codex CLI rate_limits (\(sourcePlan(planType)), monthly credit limit)",
            label: "Monthly credit limit",
            bucketKey: "spend_control_individual_limit",
            observedAt: observedAt
        )
    }

    private func purchasableCreditsWindow(
        from credits: CodexCreditsSnapshot,
        planType: String?,
        confidence: MetricConfidence,
        observedAt: Date
    ) -> QuotaWindow? {
        guard credits.usedPercent != nil || credits.balance != nil || credits.limit != nil else {
            return nil
        }
        let used = credits.usedPercent
        let limit = credits.limit ?? (used != nil ? 100 : nil)
        let remaining: Double?
        if let used, let limit {
            remaining = limit - used
        } else {
            remaining = credits.balance
        }
        return QuotaWindow(
            providerID: .codex,
            type: .credits,
            // `balance` is credits REMAINING, not used — never place it in `used`
            // (that would render an 80-of-100-remaining balance as "80% used").
            // Leave `used` nil when only a balance is known; `remaining` carries it.
            used: used,
            limit: limit,
            remaining: remaining,
            resetAt: nil,
            confidence: confidence,
            source: "Codex CLI rate_limits (\(sourcePlan(planType)), purchasable credits)",
            label: "Purchasable credits",
            bucketKey: "credits",
            observedAt: observedAt
        )
    }

    private func resetBankWindow(
        from resetBank: CodexResetBankSnapshot,
        planType: String?,
        confidence: MetricConfidence,
        observedAt: Date
    ) -> QuotaWindow? {
        guard let count = resetBank.available ?? resetBank.count else { return nil }
        let available = Double(count)
        return QuotaWindow(
            providerID: .codex,
            type: .credits,
            used: nil,
            limit: available,
            remaining: available,
            resetAt: nil,
            confidence: confidence,
            source: "Codex CLI rate_limits (\(sourcePlan(planType)), reset bank)",
            label: "Reset bank",
            bucketKey: "reset_bank",
            observedAt: observedAt
        )
    }

    private func sourceWindowLabel(for rateLimit: CodexRateLimit, type: QuotaWindowType) -> String {
        if let seconds = windowDurationSeconds(for: rateLimit) {
            if abs(seconds - CodexWindowDuration.sessionSeconds) <= CodexWindowDuration.toleranceSeconds {
                return "5h window"
            }
            if abs(seconds - CodexWindowDuration.weeklySeconds) <= CodexWindowDuration.toleranceSeconds {
                return "weekly window"
            }
            if seconds.isMultiple(of: 3600) {
                return "\(seconds / 3600)h window"
            }
            return "\(seconds)s window"
        }
        if let minutes = rateLimit.windowMinutes {
            return sourceWindow(type: type, minutes: minutes)
        }
        return type == .weekly ? "weekly window" : "session window"
    }

    private func sourcePlan(_ planType: String?) -> String {
        guard let planType, !planType.isEmpty else { return "unknown plan" }
        return "\(planType) plan"
    }

    private func sourceWindow(type: QuotaWindowType, minutes: Int?) -> String {
        if minutes == 300 {
            return "5h window"
        }
        if minutes == 10_080 {
            return "weekly window"
        }
        if let minutes, minutes.isMultiple(of: 60) {
            return "\(minutes / 60)h window"
        }
        if let minutes {
            return "\(minutes)m window"
        }
        return type == .weekly ? "weekly window" : "session window"
    }

    private nonisolated func intValue(_ value: Any?) -> Int? {
        CheckedNumericConversion.integer(value)
    }

    private nonisolated func doubleValue(_ value: Any?) -> Double? {
        if let value = value as? Double {
            return value
        }
        if let value = value as? Int {
            return Double(value)
        }
        if let value = value as? NSNumber {
            return value.doubleValue
        }
        if let value = value as? String {
            return Double(value)
        }
        return nil
    }
}

import Foundation

public actor QuotaSeriesStore {
    public static let shared = QuotaSeriesStore()

    /// Hard safety cap after hourly compaction; independent of refresh cadence.
    public static let defaultRetentionLimit = 20_000

    /// Per-series cap `(providerID, accountID, windowType, bucketKey)`. A high-frequency series
    /// can fill its own bucket but cannot evict samples from another series. The
    /// existing `defaultRetentionLimit` remains the global backstop for total on-disk
    /// size.
    public static let defaultPerSeriesRetentionLimit = 2_000

    private let now: @Sendable () -> Date
    private let directory: URL
    private let fileName: String
    private let retentionLimit: Int
    private let perSeriesRetentionLimit: Int
    private var samples: [QuotaSample] = []
    private var didLoad = false
    private var lastWrittenData: Data?
    private var needsPersist = false
    // Empty identity means the provider has accounts but no known headline: never read legacy rows for it.
    private var headlineAccountIDs: [String: String] = [:]

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        directory: URL? = nil,
        fileName: String = "quota-series.json",
        retentionLimit: Int = QuotaSeriesStore.defaultRetentionLimit,
        perSeriesRetentionLimit: Int = QuotaSeriesStore.defaultPerSeriesRetentionLimit
    ) {
        self.now = now
        if let directory {
            self.directory = directory
        } else {
            let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            let appSupport = urls.first ?? FileManager.default.temporaryDirectory
            self.directory = appSupport.appendingPathComponent("AIUsageDashboard", isDirectory: true)
        }
        self.fileName = fileName
        self.retentionLimit = max(1, retentionLimit)
        self.perSeriesRetentionLimit = max(1, perSeriesRetentionLimit)
        try? SecureFileWriter.hardenExistingDirectory(at: self.directory)
    }

    public func append(from snapshots: [ProviderSnapshot]) {
        ensureLoaded()
        let sampledAt = now()
        var didAppend = false
        let previousHeadlines = headlineAccountIDs

        for snapshot in snapshots {
            let readings: [(String?, [QuotaWindow])]
            if let accounts = snapshot.accounts, !accounts.isEmpty {
                let headline = accounts.first { $0.id == snapshot.headlineAccountID }
                headlineAccountIDs[snapshot.providerID.rawValue] = headline?.accountID ?? ""
                readings = accounts.compactMap { account in
                    guard let identity = account.accountID, !identity.isEmpty else { return nil }
                    return (identity, account.quotaWindows)
                }
            } else {
                // A transient absent account list cannot turn old unowned rows into account history.
                readings = headlineAccountIDs[snapshot.providerID.rawValue] == nil ? [(nil, snapshot.quotaWindows)] : []
            }
            for (accountID, windows) in readings {
                for window in windows {
                    guard let sample = QuotaSample(window: window, accountID: accountID, sampledAt: sampledAt) else {
                        continue
                    }
                    didAppend = record(sample) || didAppend
                }
            }
        }

        if didAppend {
            enforceRetentionLimit()
            needsPersist = true
        }
        needsPersist = needsPersist || previousHeadlines != headlineAccountIDs
        guard needsPersist else { return }
        persist()
    }

    public func samples(
        for providerID: ProviderID,
        windowType: QuotaWindowType,
        since: Date? = nil
    ) -> [QuotaSample] {
        ensureLoaded()
        return samples
            .filter { sample in
                sample.providerID == providerID &&
                    sample.accountID == headlineAccountIDs[providerID.rawValue] &&
                    sample.windowType == windowType &&
                    (since.map { sample.sampledAt >= $0 } ?? true)
            }
            .sorted { $0.sampledAt < $1.sampledAt }
    }

    /// All account-owned series for Burn's window outcomes; unlike the chart API this
    /// never selects a headline account or merges accounts. Legacy rows remain identifiable.
    public func allSamples(since: Date? = nil) -> [QuotaSample] {
        ensureLoaded()
        return samples.filter { sample in since.map { sample.sampledAt >= $0 } ?? true }
    }

    private var fileURL: URL {
        directory.appendingPathComponent(fileName)
    }

    private func ensureLoaded() {
        guard !didLoad else { return }
        didLoad = true
        guard let data = try? Data(contentsOf: fileURL),
              let container = try? Self.decoder.decode(QuotaSeriesContainer.self, from: data) else {
            return
        }
        samples = container.samples.sorted { $0.sampledAt < $1.sampledAt }
        headlineAccountIDs = container.headlineAccountIDs ?? [:]
        // A v1 file serves legacy nil-account rows until the first append supplies headline account context.
        lastWrittenData = data
        let loadedCount = samples.count
        enforceRetentionLimit()
        needsPersist = samples.count != loadedCount
    }

    private func enforceRetentionLimit() {
        // Per-series cap first so a noisy series cannot evict another series' history.
        // Within each series we keep the newest samples (oldest-first eviction).
        var kept: [QuotaSample] = []
        let grouped = Dictionary(grouping: samples) { seriesKey(for: $0) }
        for (_, seriesSamples) in grouped {
            var compacted: [QuotaSample] = []
            for sample in seriesSamples.sorted(by: { $0.sampledAt < $1.sampledAt }) {
                if let last = compacted.last {
                    switch Self.action(last: last, next: sample) {
                    case .skip: continue
                    case .replace: compacted.removeLast()
                    case .append: break
                    }
                }
                compacted.append(sample)
            }
            let trimmed = compacted.suffix(perSeriesRetentionLimit)
            kept.append(contentsOf: trimmed)
        }
        samples = kept.sorted { $0.sampledAt < $1.sampledAt }

        // Global backstop; only trims when the per-series pass still leaves the
        // total over the absolute cap.
        guard samples.count > retentionLimit else { return }
        samples = Array(samples.suffix(retentionLimit))
    }

    private func record(_ sample: QuotaSample) -> Bool {
        if let index = samples.lastIndex(where: { $0.isSameSeries(as: sample) }) {
            switch Self.action(last: samples[index], next: sample) {
            case .skip: return false
            case .replace: samples.remove(at: index)
            case .append: break
            }
        }
        samples.append(sample)
        return true
    }

    private enum SampleAction { case skip, replace, append }

    /// Unix hours are UTC and do not depend on the user's calendar or time zone.
    /// Preserve a final pre-reset row, but an already expired reset adds no rows.
    private static func action(last: QuotaSample, next: QuotaSample) -> SampleAction {
        guard floor(last.sampledAt.timeIntervalSince1970 / 3600)
            == floor(next.sampledAt.timeIntervalSince1970 / 3600) else { return .append }
        if last.hasSameReading(as: next) { return .skip }
        if let reset = last.resetAt, last.sampledAt < reset, reset <= next.sampledAt { return .append }
        return .replace
    }

    private struct SeriesKey: Hashable {
        let providerID: ProviderID
        let accountID: String?
        let windowType: QuotaWindowType
        let bucketKey: String
    }

    private func seriesKey(for sample: QuotaSample) -> SeriesKey {
        SeriesKey(providerID: sample.providerID, accountID: sample.accountID,
                  windowType: sample.windowType, bucketKey: sample.bucketKey)
    }

    private func persist() {
        let container = QuotaSeriesContainer(version: 2, samples: samples, headlineAccountIDs: headlineAccountIDs)
        guard let data = try? Self.encoder.encode(container) else { return }
        guard data != lastWrittenData else {
            needsPersist = false
            return
        }
        do {
            try SecureFileWriter.write(data, to: fileURL)
            lastWrittenData = data
            needsPersist = false
        } catch {
            // Keep the previous bytes so a later append retries the failed write.
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private struct QuotaSeriesContainer: Codable {
    let version: Int
    var samples: [QuotaSample]
    var headlineAccountIDs: [String: String]?
}

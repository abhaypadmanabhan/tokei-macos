import Foundation

/// One decode result per live fingerprint across parser instances and calendar invalidations.
/// Only encoded usage/model/tier state survives; decoded record arrays are per-read temporaries.
actor CodexCompressedLogCache {
    static let shared = CodexCompressedLogCache()

    struct Fingerprint: Hashable, Sendable {
        let size: UInt64
        let modified: Date
        let inode: UInt64
        let device: UInt64

        init?(size: UInt64, modified: Date?, inode: UInt64?, device: UInt64?) {
            guard let modified, let inode, let device else { return nil }
            self.size = size
            self.modified = modified
            self.inode = inode
            self.device = device
        }

        static func read(_ url: URL) -> Fingerprint? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let device = attributes[.systemNumber] as? NSNumber else { return nil }
            return Fingerprint(size: size.uint64Value, modified: attributes[.modificationDate] as? Date,
                               inode: inode.uint64Value, device: device.uint64Value)
        }
    }

    struct Decoded: Sendable {
        let records: [CodexUsageRecord]
        let firstEventAt: Date?
        let lastEventAt: Date?
        let malformedCount: Int
        let decoderSeconds: TimeInterval
    }

    enum Outcome: Sendable {
        case decoded(Decoded)
        case failed(String)
    }

    struct Lookup: Sendable {
        let outcome: Outcome
        let readFromDisk: Bool
        let cacheable: Bool
    }

    private enum StoredOutcome {
        case decoded(Data, first: Date?, last: Date?, malformed: Int, decoderSeconds: TimeInterval)
        case failed(String)

        init(_ outcome: Outcome) throws {
            switch outcome {
            case .decoded(let decoded):
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                self = .decoded(try encoder.encode(decoded.records), first: decoded.firstEventAt,
                                last: decoded.lastEventAt, malformed: decoded.malformedCount,
                                decoderSeconds: decoded.decoderSeconds)
            case .failed(let reason): self = .failed(reason)
            }
        }

        func load() throws -> Outcome {
            switch self {
            case let .decoded(data, first, last, malformed, seconds):
                return .decoded(Decoded(records: try PropertyListDecoder().decode([CodexUsageRecord].self, from: data),
                                        firstEventAt: first, lastEventAt: last,
                                        malformedCount: malformed, decoderSeconds: seconds))
            case .failed(let reason): return .failed(reason)
            }
        }
    }

    private struct Entry {
        let outcome: StoredOutcome
        var paths: Set<URL>
    }

    // Device + inode make /var and /private/var aliases (and hard links) share the same decode.
    private var entries: [Fingerprint: Entry] = [:]

    func entryCountForTesting() -> Int { entries.count }

    func prune() {
        entries = entries.filter { fingerprint, entry in
            entry.paths.contains { Fingerprint.read($0) == fingerprint }
        }
    }

    func read(_ url: URL, fingerprint: Fingerprint,
              parseLine: @Sendable (Data) -> CodexLineParseOutcome) -> Lookup {
        if var entry = entries[fingerprint],
           let outcome = try? autoreleasepool(invoking: { try entry.outcome.load() }) {
            entry.paths.insert(url)
            entries[fingerprint] = entry
            return Lookup(outcome: outcome, readFromDisk: false, cacheable: true)
        }
        let outcome: Outcome
        do {
            let decoded = try decode(url, parseLine: parseLine)
            guard Fingerprint.read(url) == fingerprint else { throw CacheError.changedDuringRead }
            outcome = .decoded(decoded)
        } catch let error as ZstdDecoder.DecodeError {
            outcome = .failed(error.localizedDescription)
        } catch let error as CacheError {
            outcome = .failed(error.localizedDescription)
        } catch {
            return Lookup(outcome: .failed("File could not be read"), readFromDisk: true, cacheable: false)
        }
        // Keep the binary representation, not every large optional-rich record struct.
        // A different parser/calendar can rehydrate one file without another zstd decode.
        if let stored = try? autoreleasepool(invoking: { try StoredOutcome(outcome) }) {
            entries[fingerprint] = Entry(outcome: stored, paths: [url])
        }
        return Lookup(outcome: outcome, readFromDisk: true, cacheable: true)
    }

    private func decode(_ url: URL, parseLine: (Data) -> CodexLineParseOutcome) throws -> Decoded {
        var records: [CodexUsageRecord] = []
        var first: Date?
        var last: Date?
        var framer = CodexJSONLFramer()
        var framingSeconds = 0.0
        let keep: (CodexUsageRecord) -> Void = { record in
            if let timestamp = record.timestamp {
                first = min(first ?? timestamp, timestamp)
                last = max(last ?? timestamp, timestamp)
            }
            if record.contributesUsage || record.model != nil || record.tier != nil { records.append(record) }
        }
        let start = ProcessInfo.processInfo.systemUptime
        try ZstdDecoder.decode(fileAt: url) { chunk in
            let frameStart = ProcessInfo.processInfo.systemUptime
            autoreleasepool { framer.consume(chunk, parseLine: parseLine, onRecord: keep) }
            framingSeconds += ProcessInfo.processInfo.systemUptime - frameStart
        }
        let decoderSeconds = max(0, ProcessInfo.processInfo.systemUptime - start - framingSeconds)
        let result = autoreleasepool { framer.finish(parseLine: parseLine, onRecord: keep) }
        return Decoded(records: records, firstEventAt: first, lastEventAt: last,
                       malformedCount: result.malformedCount, decoderSeconds: decoderSeconds)
    }

    private enum CacheError: Error { case changedDuringRead }
}

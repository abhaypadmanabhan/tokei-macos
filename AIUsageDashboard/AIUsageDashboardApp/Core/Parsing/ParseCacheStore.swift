import CryptoKit
import Foundation

/// The bucket rules are part of the cache fingerprint, including locale week rules.
struct ParseCacheCalendarIdentity: Codable, Equatable, Sendable {
    let identifier: String
    let timeZoneIdentifier: String
    let localeIdentifier: String?
    let firstWeekday: Int
    let minimumDaysInFirstWeek: Int

    init(_ calendar: Calendar) {
        identifier = String(describing: calendar.identifier)
        timeZoneIdentifier = calendar.timeZone.identifier
        localeIdentifier = calendar.locale?.identifier
        firstWeekday = calendar.firstWeekday
        minimumDaysInFirstWeek = calendar.minimumDaysInFirstWeek
    }
}

enum ParseCacheStore {
    /// Bump when Claude or Codex per-file parse semantics change, then update the
    /// golden hash in ParseCacheSchemaTests. Format version only tracks the envelope.
    static let parserSchemaVersion = 3

    private struct Envelope: Codable {
        let version: Int
        let parserSchemaVersion: Int
        let calendar: ParseCacheCalendarIdentity
        let payload: Data
        let digest: Data
    }

    static func defaultURL(fileName: String) -> URL? {
        guard let bundleID = Bundle.main.bundleIdentifier,
              let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        return directory.appendingPathComponent(bundleID, isDirectory: true).appendingPathComponent(fileName)
    }

    static func load<Entries: Decodable>(
        _ type: Entries.Type, from url: URL?, calendar: ParseCacheCalendarIdentity
    ) -> Entries? {
        guard let url, let data = try? Data(contentsOf: url),
              let disk = try? PropertyListDecoder().decode(Envelope.self, from: data),
              disk.version == 2, disk.parserSchemaVersion == parserSchemaVersion,
              disk.calendar == calendar,
              disk.digest == Data(SHA256.hash(data: disk.payload)) else { return nil }
        return try? autoreleasepool {
            let payload = try (disk.payload as NSData).decompressed(using: .lzfse) as Data
            return try PropertyListDecoder().decode(type, from: payload)
        }
    }

    /// Called on parser actors, never the main actor. The private, same-directory
    /// temporary file is fsynced and renamed over the destination only after encoding.
    static func save<Entries: Encodable>(
        _ entries: Entries, to url: URL, calendar: ParseCacheCalendarIdentity
    ) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        // Release the large raw plist before making the envelope's payload copy.
        // LZFSE is local to Apple platforms, just like this disposable cache.
        let payload = try autoreleasepool {
            try (encoder.encode(entries) as NSData).compressed(using: .lzfse) as Data
        }
        let disk = Envelope(version: 2, parserSchemaVersion: parserSchemaVersion,
                            calendar: calendar, payload: payload,
                            digest: Data(SHA256.hash(data: payload)))
        let data = try encoder.encode(disk)
        try SecureFileWriter.write(data, to: url)
        PerformanceProbe.emit("parse_cache_write", fields: [
            "cache": url.lastPathComponent, "bytes": String(data.count),
            "elapsed_ms": String(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        ])
    }
}

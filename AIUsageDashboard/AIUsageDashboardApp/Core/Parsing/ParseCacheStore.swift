import Compression
import CryptoKit
import Foundation
import os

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
    private static let logger = Logger(subsystem: "ai.padzy.tokei", category: "ParseCacheStore")

    /// Bump when Claude or Codex per-file parse semantics change, then update the
    /// golden hash in ParseCacheSchemaTests. Format version only tracks the envelope.
    static let parserSchemaVersion = 4
    static let formatVersion = 3
    static let maximumRawSize = 64 * 1024 * 1024

    private struct VersionHeader: Decodable {
        let version: Int
        let parserSchemaVersion: Int?
    }

    private struct Envelope: Codable {
        let version: Int
        let parserSchemaVersion: Int
        let calendar: ParseCacheCalendarIdentity
        let rawSize: Int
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
        _ type: Entries.Type, from url: URL?, calendar: ParseCacheCalendarIdentity,
        onUpgrade: () -> Void = {}
    ) -> Entries? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        // Read the version before the current envelope: older formats may lack rawSize.
        if let header = try? PropertyListDecoder().decode(VersionHeader.self, from: data),
           header.version != formatVersion || header.parserSchemaVersion != parserSchemaVersion {
            onUpgrade()
            return nil
        }
        guard let disk = try? PropertyListDecoder().decode(Envelope.self, from: data),
              disk.version == formatVersion, disk.parserSchemaVersion == parserSchemaVersion,
              (1...maximumRawSize).contains(disk.rawSize),
              disk.calendar == calendar,
              disk.digest == Data(SHA256.hash(data: disk.payload)) else { return nil }
        return autoreleasepool {
            guard let payload = decompress(disk.payload, rawSize: disk.rawSize) else { return nil }
            return try? PropertyListDecoder().decode(type, from: payload)
        }
    }

    /// Decode directly into one allocation, with one spare byte to detect output
    /// beyond the declaration and let an exact-size stream consume its end marker.
    static func decompress(_ payload: Data, rawSize: Int) -> Data? {
        // Require the LZFSE end block at the envelope boundary, then also verify
        // complete source consumption so concatenated streams cannot be accepted.
        guard (1...maximumRawSize).contains(rawSize),
              payload.suffix(4) == Data([0x62, 0x76, 0x78, 0x24]) else { return nil }
        let capacity = rawSize + 1
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        var transferred = false
        defer { if !transferred { buffer.deallocate() } }
        var stream = compression_stream(dst_ptr: buffer, dst_size: capacity, src_ptr: UnsafePointer(buffer),
                                        src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE)
            == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(&stream) }
        return payload.withUnsafeBytes { bytes -> Data? in
            guard let source = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            stream.src_ptr = source
            stream.src_size = bytes.count - 4
            stream.dst_ptr = buffer
            stream.dst_size = capacity
            // The decoder may read ahead past END. Withhold the final marker so
            // an earlier END (including a second appended stream) cannot be hidden.
            guard compression_stream_process(&stream, 0) == COMPRESSION_STATUS_OK,
                  stream.src_size == 0 else { return nil }
            stream.src_ptr = source.advanced(by: bytes.count - 4)
            stream.src_size = 4
            let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            guard status == COMPRESSION_STATUS_END, stream.src_size == 0,
                  capacity - stream.dst_size == rawSize else { return nil }
            let result = Data(bytesNoCopy: buffer, count: rawSize, deallocator: .custom { pointer, _ in
                pointer.deallocate()
            })
            transferred = true
            return result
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
        let (payload, rawSize) = try autoreleasepool {
            let raw = try encoder.encode(entries)
            guard raw.count <= maximumRawSize else {
                logger.info("Parse cache exceeds the raw-size cap (\(raw.count) bytes); skipping this checkpoint.")
                throw CocoaError(.coderInvalidValue)
            }
            return (try (raw as NSData).compressed(using: .lzfse) as Data, raw.count)
        }
        let disk = Envelope(version: formatVersion, parserSchemaVersion: parserSchemaVersion,
                            calendar: calendar, rawSize: rawSize, payload: payload,
                            digest: Data(SHA256.hash(data: payload)))
        let data = try encoder.encode(disk)
        try SecureFileWriter.write(data, to: url)
        PerformanceProbe.emit("parse_cache_write", fields: [
            "cache": url.lastPathComponent, "bytes": String(data.count), "rawSize": String(rawSize),
            "elapsed_ms": String(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        ])
    }
}

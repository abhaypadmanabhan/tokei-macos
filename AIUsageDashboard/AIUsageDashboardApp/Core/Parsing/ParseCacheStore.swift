import Compression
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
    static let parserSchemaVersion = 4
    static let formatVersion = 3
    static let maximumRawSize = 64 * 1024 * 1024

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
        _ type: Entries.Type, from url: URL?, calendar: ParseCacheCalendarIdentity
    ) -> Entries? {
        guard let url, let data = try? Data(contentsOf: url),
              let disk = try? PropertyListDecoder().decode(Envelope.self, from: data),
              disk.version == formatVersion, disk.parserSchemaVersion == parserSchemaVersion,
              (1...maximumRawSize).contains(disk.rawSize),
              disk.calendar == calendar,
              disk.digest == Data(SHA256.hash(data: disk.payload)) else { return nil }
        return autoreleasepool {
            guard let payload = decompress(disk.payload, rawSize: disk.rawSize) else { return nil }
            return try? PropertyListDecoder().decode(type, from: payload)
        }
    }

    /// Foundation's convenience decoder has no output bound. Stream into a fixed
    /// scratch buffer and reject an overrun before appending it to the raw plist.
    static func decompress(_ payload: Data, rawSize: Int) -> Data? {
        // The stream API may buffer trailing bytes after its end marker. Require the
        // LZFSE end-of-stream block at the envelope boundary as well.
        guard (1...maximumRawSize).contains(rawSize),
              payload.suffix(4) == Data([0x62, 0x76, 0x78, 0x24]) else { return nil }
        let capacity = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: 0, src_ptr: UnsafePointer(buffer),
                                        src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_LZFSE)
            == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(&stream) }
        return payload.withUnsafeBytes { bytes -> Data? in
            guard let source = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            stream.src_ptr = source
            stream.src_size = bytes.count
            var result = Data(capacity: rawSize)
            while true {
                stream.dst_ptr = buffer
                stream.dst_size = capacity
                let remaining = stream.src_size
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let written = capacity - stream.dst_size
                guard written <= rawSize - result.count else { return nil }
                result.append(buffer, count: written)
                if status == COMPRESSION_STATUS_END {
                    return stream.src_size == 0 && result.count == rawSize ? result : nil
                }
                guard status == COMPRESSION_STATUS_OK,
                      stream.src_size < remaining || written > 0 else { return nil }
            }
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
            guard raw.count <= maximumRawSize else { throw CocoaError(.coderInvalidValue) }
            return (try (raw as NSData).compressed(using: .lzfse) as Data, raw.count)
        }
        let disk = Envelope(version: formatVersion, parserSchemaVersion: parserSchemaVersion,
                            calendar: calendar, rawSize: rawSize, payload: payload,
                            digest: Data(SHA256.hash(data: payload)))
        let data = try encoder.encode(disk)
        try SecureFileWriter.write(data, to: url)
        PerformanceProbe.emit("parse_cache_write", fields: [
            "cache": url.lastPathComponent, "bytes": String(data.count),
            "elapsed_ms": String(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        ])
    }
}

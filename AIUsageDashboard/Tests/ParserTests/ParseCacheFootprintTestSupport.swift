import Compression
import Darwin
import XCTest
@testable import AIUsageDashboardCore

extension ParseCacheSchemaTests {
    func runMemoryTestInFreshProcess(_ function: String) throws -> Bool {
        // Isolate malloc pages retained by earlier tests as well as their peak.
        let name = String(function.dropLast(2))
        let selection = "\(NSStringFromClass(Self.self))/\(name)"
        let marker = "TOKEI_PARSE_CACHE_MEMORY_TEST"
        var environment = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("XCTest") && !$0.key.hasPrefix("XCInject")
        }
        environment.removeValue(forKey: "DYLD_INSERT_LIBRARIES")
        if environment[marker] == selection { return true }
        environment[marker] = selection
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xctest", "-XCTest", selection, Bundle(for: Self.self).bundlePath]
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        print("Running fresh-process memory test: \(selection)")
        try process.run()
        let output = try XCTUnwrap(String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8))
        process.waitUntilExit()
        FileHandle.standardError.write(Data(output.utf8))
        // The child has no Xcode result recorder. Preserve its successful reading
        // in the parent's result bundle even when xcodebuild -quiet hides output.
        XCTContext.runActivity(named: "\(name) footprint reading") { activity in
            let attachment = XCTAttachment(string: output)
            attachment.name = "\(name) footprint reading"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }
        XCTAssertTrue(output.contains("Executed 1 test,") && output.contains(" \(name)]'"),
                      "The fresh process must execute exactly the requested memory test.")
        XCTAssertEqual(process.terminationStatus, 0, "Fresh-process memory test failed: \(selection)\n\(output)")
        return false
    }

    func startFootprintInterval() throws -> UInt64 {
        // Exported by libSystem since macOS 10.14, but declared only in Apple's
        // internal libproc header. Keep this test-only lookup out of app code.
        let handle = try XCTUnwrap(dlopen(nil, RTLD_LAZY))
        defer { dlclose(handle) }
        let symbol = try XCTUnwrap(dlsym(handle, "proc_reset_footprint_interval"))
        let reset = unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> Int32).self)
        let before = try footprintInfo().ri_phys_footprint
        let status = reset(getpid())
        _ = try XCTUnwrap(status == 0 ? status : nil, "Could not reset footprint interval: \(errno)")
        return before
    }

    func footprintInfo() throws -> rusage_info_v4 {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return try XCTUnwrap(status == 0 ? info : nil, "Could not read footprint interval: \(errno)")
    }

    func compressedZeros(count: Int) throws -> Data {
        let chunkSize = 64 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        let zeros = [UInt8](repeating: 0, count: chunkSize)
        var stream = compression_stream(dst_ptr: buffer, dst_size: 0, src_ptr: UnsafePointer(buffer),
                                        src_size: 0, state: nil)
        XCTAssertEqual(compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_LZFSE),
                       COMPRESSION_STATUS_OK)
        defer { compression_stream_destroy(&stream) }
        return try zeros.withUnsafeBufferPointer { source in
            var remaining = count
            var payload = Data()
            repeat {
                let inputSize = min(remaining, chunkSize)
                stream.src_ptr = try XCTUnwrap(source.baseAddress)
                stream.src_size = inputSize
                remaining -= inputSize
                repeat {
                    stream.dst_ptr = buffer
                    stream.dst_size = chunkSize
                    let flags = remaining == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let status = compression_stream_process(&stream, flags)
                    payload.append(buffer, count: chunkSize - stream.dst_size)
                    if status == COMPRESSION_STATUS_END { return payload }
                    guard status == COMPRESSION_STATUS_OK else { throw CocoaError(.coderInvalidValue) }
                } while stream.src_size > 0 || remaining == 0
            } while remaining > 0
            throw CocoaError(.coderInvalidValue)
        }
    }

}

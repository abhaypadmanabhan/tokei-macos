import Foundation
import XCTest
@testable import AIUsageDashboardCore

enum ReviewCLIProbe {
    struct Output {
        let pid: Int32
        let status: Int32
        let reason: Process.TerminationReason
        let text: String
        let stderr: String
    }

    static func run(
        _ arguments: [String], snapshot: AgentSnapshot? = nil, closedOutput: Bool = false, rawSnapshot: String? = nil,
        environment: [String: String] = [:], currentDirectory: URL? = nil
    ) throws -> Output {
        let directory = try CLITestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = Process()
        process.executableURL = Bundle(for: FrameCapture.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("tokei")
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        if let snapshot {
            let url = try CLITestSupport.writeSnapshot(snapshot, in: directory)
            var environment = ProcessInfo.processInfo.environment
            environment["TOKEI_SNAPSHOT_PATH"] = url.path
            process.environment = environment
        }
        if snapshot == nil {
            let url = directory.appendingPathComponent("snapshot.json")
            if let rawSnapshot { try Data(rawSnapshot.utf8).write(to: url) }
            var environment = ProcessInfo.processInfo.environment
            environment["TOKEI_SNAPSHOT_PATH"] = url.path
            process.environment = environment
        }
        process.environment?.merge(environment) { _, override in override }
        let errors = Pipe()
        let output = Pipe()
        process.standardOutput = output
        process.standardError = errors
        if closedOutput { try output.fileHandleForReading.close() }
        try process.run()
        let data = closedOutput ? Data() : output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(pid: process.processIdentifier, status: process.terminationStatus,
                      reason: process.terminationReason,
                      text: String(bytes: data, encoding: .utf8) ?? "",
                      stderr: String(bytes: errorData, encoding: .utf8) ?? "")
    }
}

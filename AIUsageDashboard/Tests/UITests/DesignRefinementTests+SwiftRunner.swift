import XCTest

extension DesignRefinementTests {
    func runSwift(_ code: String, typeCheck: Bool = false) throws -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-refinement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("main.swift")
        let log = folder.appendingPathComponent("output")
        try code.write(to: main, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: typeCheck ? "/usr/bin/swiftc" : "/usr/bin/swift")
        process.arguments = typeCheck ? ["-typecheck", main.path] : [main.path]
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let output = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, output)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

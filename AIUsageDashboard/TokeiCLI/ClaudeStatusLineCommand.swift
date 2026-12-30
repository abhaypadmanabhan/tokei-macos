import Foundation

enum ClaudeStatusLineCommand {
    static func run(arguments: [String]) -> Int32 {
        guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else { return 64 }
        let home = URL(fileURLWithPath: arguments[0], isDirectory: true)
        let statusLine = ClaudeStatusLine(home: home)
        let config = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        do {
            let input = try FileHandle.standardInput.readToEnd() ?? Data()
            try statusLine.capture(input, registrationID: id, configOverride: config)
        } catch {
            // A capture failure must not change the user's status-line output.
        }
        guard statusLine.showsWaste(registrationID: id, configOverride: config) else { return 0 }
        let url = home.appendingPathComponent("Library/Application Support/AIUsageDashboard/agent-snapshot.json")
        let reader = SnapshotReader(fileURL: url, appIsRunning: { nil })
        if let snapshot = try? reader.read(), let note = RouteFormatting.statusLine(snapshot, now: reader.now()) {
            print("\n" + note)
        }
        return 0
    }
}

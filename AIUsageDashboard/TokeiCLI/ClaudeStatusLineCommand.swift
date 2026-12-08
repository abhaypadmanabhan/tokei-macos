import Foundation

enum ClaudeStatusLineCommand {
    static func run(arguments: [String]) -> Int32 {
        guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else { return 64 }
        let home = URL(fileURLWithPath: arguments[0], isDirectory: true)
        do {
            let input = try FileHandle.standardInput.readToEnd() ?? Data()
            try ClaudeStatusLine(home: home).capture(
                input, registrationID: id,
                configOverride: ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            )
            return 0
        } catch {
            return 1
        }
    }
}

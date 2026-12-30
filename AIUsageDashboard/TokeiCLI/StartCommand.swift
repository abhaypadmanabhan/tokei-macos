import Foundation
import Darwin

enum StartCommand {
    private struct Options {
        var printOnly = false
        var provider: String?
        var agentArguments: [String] = []
    }

    static func run(arguments: [String], reader: SnapshotReader = SnapshotReader()) -> Int32 {
        guard let options = parse(arguments) else {
            write("tokei start: invalid arguments; use --print, --for <provider ID> and -- <agent args>.")
            return 64
        }
        guard let snapshot = try? reader.read() else {
            write(reader.missingSnapshotAdvice())
            return 69
        }
        let route = RouteFormatting.output(snapshot, now: reader.now(), provider: options.provider,
                                           appIsRunning: reader.appIsRunning)
        guard route.exitCode == 0 else {
            write(RouteFormatting.render(route))
            return route.exitCode
        }
        for row in route.rows where row.disposition == "ready" {
            guard let command = RouteCopy.copyCommand(for: row.provider) else {
                write("Skipping \(row.providerName): no launch command.")
                continue
            }
            guard let executable = executableOnPath(command) else {
                write("Skipping \(row.providerName): \(command) is not on PATH.")
                continue
            }
            let account = row.accountLabel.map { " (\($0))" } ?? ""
            let selector = selector(for: row, snapshot: snapshot)
            let accountCount = snapshot.providers.first(where: { $0.id == row.provider })?.accounts?.count ?? 0
            if selector == nil && (row.accountLabel != nil || accountCount > 1) {
                write("Skipping \(row.providerName)\(account): its saved profile folder is missing or unusable.")
                continue
            }
            let reset = row.secondsToReset.map { "resets in \(RouteFormatting.countdown($0))" } ?? "reset unknown"
            write("Starting \(row.providerName)\(account): \(Int(row.remainingPercent.rounded()))% unused, \(reset)")
            if options.printOnly { return 0 }
            for (key, value) in selector?.env ?? [:] {
                guard setenv(key, value, 1) == 0 else {
                    write("tokei start: could not set the account selector.")
                    return 69
                }
            }
            return replaceProcess(executable, arguments: [command] + options.agentArguments)
        }
        write("tokei start: no ready plan could be started.")
        return 69
    }

    private static func parse(_ arguments: [String]) -> Options? {
        var options = Options()
        var seen = Set<String>()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                options.agentArguments = Array(arguments.dropFirst(index + 1))
                return options
            }
            guard seen.insert(argument).inserted else { return nil }
            switch argument {
            case "--print": options.printOnly = true
            case "--for":
                index += 1
                guard index < arguments.count, SnapshotReader.providerIDs.contains(arguments[index]) else { return nil }
                options.provider = arguments[index]
            default: return nil
            }
            index += 1
        }
        return options
    }

    private static func executableOnPath(_ command: String) -> String? {
        guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
        for component in path.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = component.isEmpty ? "." : String(component)
            let url = URL(fileURLWithPath: directory).appendingPathComponent(command)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
               FileManager.default.isExecutableFile(atPath: url.path) { return url.path }
        }
        return nil
    }

    private static func selector(for row: AgentRouteRow, snapshot: AgentSnapshot) -> AccountSelector? {
        // RouteFormatting assigns public IDs from the original ranked array's
        // position. RoutePlan's source ID keeps the provider account's one-based
        // position before ranking. Neither display labels nor profile paths are IDs.
        guard let source = snapshot.route?.rows.enumerated().first(where: {
            "\($0.element.provider):\($0.offset + 1)" == row.id
        })?.element,
        let suffix = source.id.split(separator: ":").last, let ordinal = Int(suffix), ordinal > 0,
        source.id == "\(row.provider):\(ordinal)",
        let accounts = snapshot.providers.first(where: { $0.id == row.provider })?.accounts,
        accounts.indices.contains(ordinal - 1) else { return nil }
        return accounts[ordinal - 1].selector?.executable(forProvider: row.provider)
    }

    private static func replaceProcess(_ executable: String, arguments: [String]) -> Int32 {
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }) else { return 69 }
        let error = argv.withUnsafeMutableBufferPointer { buffer -> Int32 in
            guard let address = buffer.baseAddress else { return ENOMEM }
            execv(executable, address)
            return errno
        }
        write("tokei start: could not start \(arguments[0]): \(String(cString: strerror(error))).")
        return 69
    }

    private static func write(_ text: String) {
        // Unbuffered output must reach the terminal before exec replaces us.
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}

import XCTest
@testable import AIUsageDashboardCore

final class PopoverQuotaPresentationTests: XCTestCase {
    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    func testPopoverEmitsOneQuotaReadingFromItsRouteRecommendation() throws {
        let now = Date(timeIntervalSince1970: 1_794_582_000)
        let snapshots = DemoFixture.snapshots(now: now)
        let suggestion = RouteSuggestion.make(
            RoutePlan.make(snapshots: snapshots, now: now), snapshots: snapshots, now: now
        )
        XCTAssertEqual(suggestion.target, .codex)
        XCTAssertTrue(suggestion.detail.contains("64% left"), suggestion.detail)
        XCTAssertEqual(suggestion.detail.components(separatedBy: "%").count - 1, 1)
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertFalse(menu.contains("Text(\"Tightest quota\")"),
                       "The route is the quota reading; do not repeat a second summary percentage")
        XCTAssertEqual(menu.components(separatedBy: "RouteNextView(").count - 1, 1)
        XCTAssertFalse(menu.contains("PaceLine("),
                       "Removing the duplicate reading also removes its orphaned pace and owner block")
        XCTAssertTrue(menu.contains("Text(\"Plan value\")"))
    }

    func testPopoverSpokenQuotaAndBaselineUsePercentLeft() throws {
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertFalse(menu.contains("var base = \"tightest quota"))
        XCTAssertTrue(menu.contains("percent left, "))
        XCTAssertTrue(menu.contains("% left\""), "The baseline help must say which direction it measures")
        XCTAssertFalse(menu.contains("last period at"), "Do not switch back to used percent in the same spoken row")
    }

    /// Exercise the production warning selector and shared formatter without launching the app.
    /// Extracting the declaration first makes a removed warning fail by assertion on old code.
    func testRunOutWarningUsesTheRealPaceAndMatchesVisibleAndSpokenRows() throws {
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        let warning = try declaration("private func providerRunOutWarning(", in: menu)
        let tightest = try declaration("private func tightestUtil(", in: menu)
        let rows = try declaration("private var agents:", in: menu)
        XCTAssertTrue(rows.contains("if let warning = providerRunOutWarning(snapshot)"))
        XCTAssertTrue(rows.contains(#"Text("\(snapshot.displayName): \(warning)")"#))
        let spoken = try declaration("private func rowAccessibilityValue(", in: menu)
        XCTAssertTrue(spoken.contains("providerRunOutWarning(snapshot)"))
        XCTAssertTrue(spoken.contains(#"warning.map { ". \($0)" }"#))
        let paceCopy = try source("UI/Components/PaceCopy.swift")
        let metric = try declaration("private enum AgentMetric:", in: menu)
        let displayed = try declaration("private var displayedAgents:", in: menu)
        let percent = try declaration("private func tightestPercent(", in: menu)
        let metadata = try source("UI/Components/ProviderMetadata.swift")
        let program = paceCopy + "\n" + (try declaration("enum StatusRows", in: metadata)) + "\n" + """
        @MainActor private struct WarningProbe {
            let viewModel: DashboardViewModel
            let clock: Date
            \(metric.replacingOccurrences(of: "private enum", with: "enum"))
            var agentMetric: AgentMetric = .quota
            var rowSnapshots: [ProviderSnapshot] { viewModel.snapshots }
            func statusLine(for row: ProviderSnapshot) -> String? { row.authStatus == .error ? "Failed" : nil }
            func shown() -> [ProviderSnapshot] { displayedAgents }
            \(displayed)
            \(percent)
            func warning(_ snapshot: ProviderSnapshot) -> String? { providerRunOutWarning(snapshot) }
            \(warning)
            \(tightest)
        }
        """ + "\n" + probeMain
        let demo = try String(contentsOf: app.appendingPathComponent("App/DemoFixture.swift"), encoding: .utf8)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-forecast-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("Probe.swift")
        try (program + "\n" + demo).write(to: main, atomically: true, encoding: .utf8)
        let products = Bundle(for: DashboardViewModel.self).bundleURL.deletingLastPathComponent()
        let executable = folder.appendingPathComponent("probe")
        try run(["/usr/bin/swiftc", "-parse-as-library", "-DDEBUG", "-F", products.path,
                 "-framework", "AIUsageDashboardCore", "-Xlinker", "-rpath", "-Xlinker", products.path,
                 main.path, "-o", executable.path], folder: folder)
        let tokens = try run([executable.path, "--tokens-only", "-AppleLocale", "en_GB"],
                             folder: folder, timeZone: "UTC")
        XCTAssertTrue(tokens.contains("PASS Tokens has no run-out warning"), tokens)
        let output = try run([executable.path, "-AppleLocale", "en_GB"], folder: folder, timeZone: "UTC")
        XCTAssertTrue(output.contains("PASS Cursor: Runs out ~Sat 05:45, 6 days before reset"), output)
        XCTAssertTrue(output.contains("missing-duration fixture hide the warning"), output)
        XCTAssertTrue(output.contains("all four Quota run-outs retain one warning each"), output)
        print(output)
    }

    private let probeMain = """
        @main private struct Probe {
            @MainActor static func main() throws {
                // Wednesday 2026-10-28 09:00 UTC. Cursor has used 88% in 21 days.
                let now = Date(timeIntervalSince1970: 1_793_178_000)
                let model = DashboardViewModel(now: { now })
                let probe = WarningProbe(viewModel: model, clock: now)
                func snapshot(used: Double, duration: TimeInterval? = 30 * 86400,
                              resetIn: TimeInterval = 9 * 86400) -> ProviderSnapshot {
                    ProviderSnapshot(providerID: .cursor, displayName: "Cursor", authStatus: .authenticated,
                        quotaWindows: [QuotaWindow(providerID: .cursor, type: .monthly, used: used, limit: 100,
                            resetAt: now.addingTimeInterval(resetIn), confidence: .providerReported,
                            source: "test", observedAt: now, windowDuration: duration)],
                        todayUsage: .unavailable, weekUsage: .unavailable)
                }
                func warning(_ snapshot: ProviderSnapshot) -> String? {
                    model.snapshots = [snapshot]
                    return probe.warning(snapshot)
                }
                let ahead = snapshot(used: 88)
                model.snapshots = [ahead]
                var tokens = probe
                tokens.agentMetric = .tokens
                if CommandLine.arguments.contains("--tokens-only") {
                    precondition(tokens.warning(ahead) == nil, "Tokens must never show a run-out warning")
                    print("PASS Tokens has no run-out warning")
                    return
                }
                // Four honest projected run-outs: the fourth must remain reachable in Quota.
                let providers: [ProviderID] = [.cursor, .claudeCode, .codex, .gemini]
                model.snapshots = providers.map { id in
                    ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                        quotaWindows: [QuotaWindow(providerID: id, type: .weekly, used: 88, limit: 100,
                            resetAt: now.addingTimeInterval(3.5 * 86400), confidence: .providerReported,
                            source: "test", observedAt: now)], todayUsage: .unavailable, weekUsage: .unavailable)
                }
                precondition(probe.shown().count == 4, "Warnings beyond the cap must remain visible")
                for row in probe.shown() {
                    precondition(probe.warning(row) != nil, "Every projected Quota row keeps its warning")
                    precondition(tokens.warning(row) == nil, "Tokens must stay warning-free")
                }
                print("PASS Tokens has no warnings; all four Quota run-outs retain one warning each")
                // Quiet lower-ranked rows disappear; warning and failure rows remain in rank order.
                let quiet: [ProviderID] = [.claudeCode, .codex, .cursor, .gemini, .grok]
                model.snapshots = quiet.enumerated().map { index, id in
                    ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                        quotaWindows: [QuotaWindow(providerID: id, type: .monthly, used: Double(50 - index), limit: 100,
                            resetAt: now.addingTimeInterval(15 * 86400),
                            confidence: .providerReported, source: "test",
                            observedAt: now, windowDuration: 30 * 86400)],
                        todayUsage: .unavailable, weekUsage: .unavailable)
                }
                precondition(probe.shown().map(\\.providerID) == Array(quiet.prefix(3)),
                    "Quota must cap quiet rows at three")
                model.snapshots.append(ProviderSnapshot(providerID: .cline, displayName: "Cline", authStatus: .error,
                    todayUsage: .unavailable, weekUsage: .unavailable))
                // Small used percentage but very early in a monthly window: still a projected run-out.
                model.snapshots.append(ProviderSnapshot(providerID: .antigravity, displayName: "Antigravity",
                    authStatus: .authenticated,
                    quotaWindows: [QuotaWindow(providerID: .antigravity, type: .monthly, used: 30, limit: 100,
                        resetAt: now.addingTimeInterval(25 * 86400),
                        confidence: .providerReported, source: "test",
                            observedAt: now, windowDuration: 30 * 86400)],
                    todayUsage: .unavailable, weekUsage: .unavailable))
                precondition(probe.shown().map(\\.providerID) == Array(quiet.prefix(3)) + [.antigravity, .cline],
                    "Warning and failure rows must survive below top three, without quiet extra rows")
                print("PASS Quota caps quiet rows and retains lower-ranked warning and failure")
                precondition(warning(ahead) == "Runs out ~Sat 05:45, 6 days before reset",
                             warning(ahead) ?? "missing warning")
                print("PASS Cursor: Runs out ~Sat 05:45, 6 days before reset (shared five-minute rounding)")
                // On pace includes a slight overrun inside the five-point tolerance band.
                for used in [70.0, 74.0, 50.0] {
                    precondition(warning(snapshot(used: used)) == nil, "on/under pace must stay quiet")
                }
                precondition(warning(snapshot(used: 88, duration: nil)) == nil, "missing monthly duration")
                precondition(warning(snapshot(used: 88, resetIn: 0)) == nil, "expired window")
                precondition(warning(snapshot(used: 0)) == nil, "projected past reset")
                precondition(warning(snapshot(used: 88, resetIn: 29.5 * 86400)) == nil, "too early to project")
                precondition(warning(snapshot(used: 100)) == nil, "already exhausted is not a projection")
                let store = UserDefaults.standard
                var arguments = store.volatileDomain(forName: UserDefaults.argumentDomain)
                arguments["TokeiDemoCursorPace"] = "missing-duration"
                store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
                model.snapshots = DemoFixture.snapshots(now: now)
                precondition(probe.warning(model.snapshot(for: .cursor)!) == nil, "missing-duration demo fixture")
                print("PASS on pace, under pace, after reset, too early, exhausted "
                      + "and missing-duration fixture hide the warning")
            }
        }
    """

    private func declaration(_ signature: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: signature))
        let open = try XCTUnwrap(text[start.lowerBound...].firstIndex(of: "{"))
        var depth = 0
        for index in text[open...].indices {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1 }
            if depth == 0 { return String(text[start.lowerBound...index]) }
        }
        throw NSError(domain: "Unclosed production declaration", code: 1)
    }

    @discardableResult
    private func run(_ arguments: [String], folder: URL, timeZone: String? = nil) throws -> String {
        let output = folder.appendingPathComponent("output")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        if let timeZone {
            var environment = ProcessInfo.processInfo.environment
            environment["TZ"] = timeZone
            process.environment = environment
        }
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }
}

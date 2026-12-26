import XCTest
@testable import AIUsageDashboardCore

final class PopoverQuotaPresentationTests: XCTestCase {
    var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    private func source(_ path: String) throws -> String {
        if path == "UI/MenuBar/MenuBarView.swift" {
            return try menuBarSource(at: app.appendingPathComponent(path))
        }
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    func testDisclosureAccessibilityLabelsMatchTheirVisibleText() throws {
        for (path, signature) in [
            ("UI/Components/RouteNextView.swift", "var disclosure:"),
            ("UI/MenuBar/MenuBarView.swift", "var quotaDisclosure:")
        ] {
            let button = try declaration(signature, in: source(path))
            let textStart = try XCTUnwrap(button.range(of: "Text("))
            let textEnd = try XCTUnwrap(button[textStart.upperBound...].firstIndex(of: "\n"))
            let visible = String(button[textStart.upperBound..<textEnd]).trimmingCharacters(in: .whitespaces)
            let labelStart = try XCTUnwrap(button.range(of: ".accessibilityLabel("))
            let labelEnd = try XCTUnwrap(button[labelStart.upperBound...].firstIndex(of: "\n"))
            let spoken = String(button[labelStart.upperBound..<labelEnd]).trimmingCharacters(in: .whitespaces)
            XCTAssertEqual(spoken, visible, "Voice Control must be able to say the visible disclosure text: \(path)")
        }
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
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        XCTAssertFalse(menu.contains("Text(\"Tightest quota\")"),
                       "The route is the quota reading; do not repeat a second summary percentage")
        XCTAssertEqual(suggestion.compactSummary?.name, "Codex")
        XCTAssertEqual(suggestion.compactSummary?.remaining, "64% left")
        XCTAssertEqual(suggestion.compactSummary?.provider, .codex)
        XCTAssertFalse(menu.contains("RouteNextView("))
        XCTAssertTrue(menu.contains("let route = suggestion.compactSummary"))
        let empty = RouteSuggestion.make(RoutePlan.make(snapshots: [], now: now), now: now)
        XCTAssertNil(empty.compactSummary)
        XCTAssertFalse(menu.contains("PaceLine("),
                       "Removing the duplicate reading also removes its orphaned pace and owner block")
        XCTAssertTrue(menu.contains("Text(\"plan value\")"))
    }

    func testPopoverSpokenQuotaAndBaselineUsePercentLeft() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        XCTAssertFalse(menu.contains("var base = \"tightest quota"))
        XCTAssertTrue(menu.contains("percent left, "))
        XCTAssertTrue(menu.contains("% left\""), "The baseline help must say which direction it measures")
        XCTAssertFalse(menu.contains("last period at"), "Do not switch back to used percent in the same spoken row")
    }

    /// Exercise the production warning selector and shared formatter without launching the app.
    /// Extracting the declaration first makes a removed warning fail by assertion on old code.
    func testRunOutWarningUsesTheRealPaceAndMatchesVisibleAndSpokenRows() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let rows = try declaration("var agents:", in: menu)
        XCTAssertTrue(rows.contains("if let warning = providerRunOutWarning(snapshot)"))
        XCTAssertTrue(rows.contains(#"Text(compactRunOut(snapshot))"#))
        let spoken = try declaration("func rowAccessibilityValue(", in: menu)
        XCTAssertTrue(spoken.contains("providerRunOutWarning(snapshot)"))
        XCTAssertTrue(spoken.contains(#"warning.map { ". \($0)" }"#))
        let program = try warningProbeProgram(menu: menu)
        let demo = try [
            "App/DemoFixture.swift", "App/DemoFixture+Route.swift",
            "App/DemoFixture+Empty.swift", "App/DemoMorningProof.swift"
        ]
            .map(source).joined(separator: "\n")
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
        XCTAssertTrue(output.contains("PASS Grok Build: Runs out ~Sat 05:45, 6 days before reset"), output)
        XCTAssertTrue(output.contains("missing-duration fixture hide the warning"), output)
        XCTAssertTrue(output.contains("all four Quota run-outs retain one warning each"), output)
        print(output)
    }

    private func warningProbeProgram(menu: String) throws -> String {
        let warning = try declaration("func providerRunOutWarning(", in: menu)
        let tightest = try declaration("func tightestUtil(", in: menu)
        let paceCopy = try source("UI/Components/PaceCopy.swift")
        let metric = try declaration("enum AgentMetric:", in: menu)
        let displayed = try declaration("var displayedAgents:", in: menu)
        let percent = try declaration("func tightestPercent(", in: menu)
        let ranking = try declaration("var rankedAgents:", in: menu)
        let collapsed = try declaration("var collapsedQuotaAgents:", in: menu)
        let hiddenCount = try declaration("var quotaHiddenCount:", in: menu)
        let metadata = try source("UI/Components/ProviderMetadata.swift")
        return paceCopy + "\n" + (try declaration("enum StatusRows", in: metadata)) + "\n" + """
        @MainActor private struct WarningProbe {
            let viewModel: DashboardViewModel
            let clock: Date
            \(metric.replacingOccurrences(of: "private enum", with: "enum"))
            var agentMetric: AgentMetric = .quota
            var quotaExpanded = false
            var rowSnapshots: [ProviderSnapshot] { viewModel.snapshots }
            func statusLine(for row: ProviderSnapshot) -> String? { row.authStatus == .error ? "Failed" : nil }
            func shown() -> [ProviderSnapshot] { displayedAgents }
            var hidden: Int { quotaHiddenCount }
            \(displayed)
            \(ranking)
            \(collapsed)
            \(hiddenCount)
            \(percent)
            func warning(_ snapshot: ProviderSnapshot) -> String? { providerRunOutWarning(snapshot) }
            \(warning)
            \(tightest)
        }
        """ + "\n" + probeMain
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
                    ProviderSnapshot(providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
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
                precondition(probe.hidden == 0, "No disclosure when every row is already visible")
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
                precondition(probe.shown().map(\\.providerID) == Array(quiet.prefix(4)),
                    "Quota must cap quiet rows at four")
                precondition(probe.hidden == 1, "Only omitted rows count as more")
                var expanded = probe
                expanded.quotaExpanded = true
                precondition(expanded.shown().map(\\.providerID) == quiet,
                    "Expanding Quota must reveal every hidden row in rank order")
                precondition(expanded.hidden == 1, "Expanded disclosure must remain available to collapse")
                var expandedTokens = expanded
                expandedTokens.agentMetric = .tokens
                precondition(expandedTokens.shown().count == 4, "Quota expansion must not expand Tokens")
                expanded.quotaExpanded = false
                precondition(expanded.shown().map(\\.providerID) == Array(quiet.prefix(4)),
                    "Collapsing Quota must restore its top-four cap")
                print("PASS Quota expands all five rows and collapses back to four")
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
                precondition(probe.shown().map(\\.providerID) == Array(quiet.prefix(2)) + [.antigravity, .cline],
                    "Warning and failure rows must survive below top three, without quiet extra rows")
                precondition(probe.hidden == 3, "Attention rows are visible, never counted as hidden")
                expanded.quotaExpanded = true
                precondition(expanded.shown().count == 7, "Expanded rows keep warnings and failures once each")
                expanded.quotaExpanded = false
                precondition(expanded.shown().map(\\.providerID) == probe.shown().map(\\.providerID),
                    "Collapsing must keep the same warning and failure exceptions")
                for count in 0...4 {
                    model.snapshots = Array(model.snapshots.prefix(count))
                    precondition(probe.shown().count == min(count, 4), "Quiet rows use the top-four cap")
                    precondition(probe.hidden == max(0, count - 4), "Four quiet rows hide exactly one")
                    // Restore before the next case so this loop tests every count.
                    model.snapshots = quiet.enumerated().map { index, id in
                        ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                            quotaWindows: [QuotaWindow(providerID: id, type: .monthly,
                                used: Double(50 - index), limit: 100,
                                resetAt: now.addingTimeInterval(15 * 86400), confidence: .providerReported,
                                source: "test", observedAt: now, windowDuration: 30 * 86400)],
                            todayUsage: .unavailable, weekUsage: .unavailable)
                    }
                }
                print("PASS Quota caps quiet rows and retains lower-ranked warning and failure")
                precondition(warning(ahead) == "Runs out ~Sat 05:45, 6 days before reset",
                             warning(ahead) ?? "missing warning")
                print("PASS Grok Build: Runs out ~Sat 05:45, 6 days before reset (shared five-minute rounding)")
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

}

extension PopoverQuotaPresentationTests {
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

extension PopoverQuotaPresentationTests {
    func testLongAccountLabelKeepsQuotaSeparate() throws {
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var arguments = original
        arguments["TokeiDemoRoute"] = "long-label"
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        let now = Date(timeIntervalSince1970: 1_794_582_000)
        let snapshots = DemoFixture.snapshots(now: now)
        let suggestion = RouteSuggestion.make(
            RoutePlan.make(snapshots: snapshots, now: now), snapshots: snapshots, now: now
        )
        XCTAssertEqual(suggestion.compactSummary?.remaining, "64% left")
        XCTAssertEqual(suggestion.compactSummary?.name,
                       "Codex (demo-workspace-with-a-very-long-account-label)")
        XCTAssertTrue(suggestion.spoken.contains("demo-workspace-with-a-very-long-account-label"))
    }

    func testTokensHoverUsesTokenReadingAndConfidence() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let rows = try declaration("var agents:", in: menu)
        XCTAssertTrue(rows.contains(".help(rowAccessibilityValue(snapshot))"))
        XCTAssertFalse(rows.contains(".help(quotaCaption(snapshot)"))
        let spoken = try declaration("func rowAccessibilityValue(", in: menu)
        let tokens = try XCTUnwrap(spoken.components(separatedBy: "case .tokens:").last?
            .components(separatedBy: "case .quota:").first)
        XCTAssertTrue(tokens.contains("ConfidenceSource.caption(snapshot.todayUsage.confidence)"))
        XCTAssertTrue(tokens.contains("!viewModel.todayIsUnknown"))
        XCTAssertTrue(tokens.contains("snapshot.todayUsage.totalTokens != nil"))
        XCTAssertTrue(tokens.contains("tokens today"))
    }

    func testFailingRowNavigationHintOverridesTooltip() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let row = try declaration("func statusRow(", in: menu)
        let navigation = try XCTUnwrap(row.components(separatedBy: "Spacer(minLength: 8)").first)
        let tooltip = try XCTUnwrap(navigation.range(of: ".help("))
        let hint = try XCTUnwrap(navigation.range(of: ".accessibilityHint("))
        XCTAssertLessThan(tooltip.lowerBound, hint.lowerBound,
                          "SwiftUI help replaces the AX hint; set the navigation hint last")
        XCTAssertTrue(navigation.contains("Opens \\(snapshot.displayName) in the dashboard"))
        XCTAssertEqual(navigation.components(separatedBy: ".accessibilityValue(").count - 1, 1)
    }

    func testFailingRowsKeepOneVisibleNameAndSeparateNavigationFromAction() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let row = try declaration("func statusRow(", in: menu)
        XCTAssertEqual(row.components(separatedBy: "Text(snapshot.displayName)").count - 1, 1)
        XCTAssertTrue(row.contains("Text(status.action == .retry ? \"Couldn't reach\" : status.text)"))
        XCTAssertTrue(row.contains("Button { openProvider(snapshot.providerID) } label:"))
        XCTAssertTrue(row.contains(".keyboardActivation { openProvider(snapshot.providerID) }"))
        XCTAssertTrue(row.contains("perform(action, for: snapshot.providerID)"))
        XCTAssertTrue(row.contains(".help(status.text + \". \" + rowAccessibilityValue(snapshot))"))
        XCTAssertTrue(row.contains(".opacity(0.5)"))
        XCTAssertFalse(row.contains(".lineLimit("), "The status must wrap without cutting off")
        let failing = try declaration("var failingRows:", in: menu)
        XCTAssertTrue(failing.contains("statusRow(status, provider: snapshot)"))
        for state: AccountQuotaStatus in [.expiredCredentials, .requestFailed, .cooldown] {
            let status = try XCTUnwrap(ProviderStatusLine.line(
                statuses: [state], provider: "Grok Build", retryAt: nil))
            let text = "Grok Build " + (status.action == .retry ? "Couldn't reach" : status.text)
            XCTAssertEqual(text.components(separatedBy: "Grok Build").count - 1, 1)
        }
    }
}

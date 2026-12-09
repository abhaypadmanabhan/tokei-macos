import XCTest
@testable import AIUsageDashboardCore

final class PopoverHeaderTests: XCTestCase {
    var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    func testUpgradeHeaderFollowsRealCacheDiscardAndRefreshCompletion() throws {
        let copy = try String(
            contentsOf: app.appendingPathComponent("UI/Components/SavedAgeCopy.swift"), encoding: .utf8
        )
        let theme = try String(
            contentsOf: app.appendingPathComponent("UI/Components/PadzyTheme.swift"), encoding: .utf8
        )
        let output = try probe(theme + "\n" + copy + "\n" + upgradeProbe)
        XCTAssertTrue(output.contains(
            "PASS upgrade, ordinary, missing, corrupt and calendar caches; completion"
        ), output)
    }

    func testFailedRefreshAfterCacheDiscardClearsTheUpgradeState() throws {
        let files = ["UI/Components/PadzyTheme.swift", "UI/Components/SavedAgeCopy.swift"]
        let production = try files.map { try String(contentsOf: app.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        let output = try probe(production + "\n" + upgradeProbe, arguments: ["--failure-only"])
        XCTAssertTrue(output.contains("PASS provider failed after cache discard; upgrade state cleared"), output)
    }

    func testIdleAgeLineHidesAfterFiveSecondsUntilOlderThanFiveMinutes() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        func line(age: TimeInterval, updating: Bool = false, upgrade: Bool = false) -> String? {
            SavedAgeCopy.refreshLine(dataAt: now.addingTimeInterval(-age), now: now,
                                     updating: updating, refreshingAfterUpdate: upgrade,
                                     completedAt: now.addingTimeInterval(-age))
        }
        XCTAssertEqual(line(age: 0), "Updated just now")
        XCTAssertEqual(line(age: 4.9), "Updated just now")
        for age in [5.0, 60, 299, 300] { XCTAssertNil(line(age: age), "Idle age \(age)") }
        XCTAssertEqual(line(age: 301), "Updated 5 min ago")
        XCTAssertEqual(line(age: 720), "Updated 12 min ago")
        XCTAssertEqual(line(age: 20, updating: true), "Updating…")
        XCTAssertEqual(line(age: 720, updating: true), "Updating…")
        XCTAssertEqual(line(age: 20, updating: true, upgrade: true), "Refreshing after update…")
        XCTAssertEqual(line(age: 20, upgrade: true), "Refreshing after update…")
    }

    func testCompletionUsesTheRefreshClockWithoutHidingOldData() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let dataAt = now.addingTimeInterval(-20)
        XCTAssertEqual(SavedAgeCopy.refreshLine(dataAt: dataAt, now: now, updating: false,
            refreshingAfterUpdate: false, completedAt: now), "Updated just now")
        XCTAssertNil(SavedAgeCopy.refreshLine(dataAt: dataAt, now: now.addingTimeInterval(5), updating: false,
            refreshingAfterUpdate: false, completedAt: now))
        XCTAssertEqual(SavedAgeCopy.refreshLine(dataAt: now.addingTimeInterval(-720), now: now,
            updating: false, refreshingAfterUpdate: false, completedAt: now), "Updated 12 min ago")
    }

    func testBurnHeaderFitsAtPopoverWidthWithAndWithoutCost() throws {
        let strip = try String(contentsOf: app.appendingPathComponent("UI/Burn/BurnStrip.swift"), encoding: .utf8)
        guard strip.contains("BurnCopy.stripCaption(snapshot.today)") else {
            return XCTFail("The popover must use its short token caption")
        }
        let menu = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertTrue(menu.contains(".frame(width: 300)"))
        for metric in ["HStack(spacing: 12)", "diameter: 44", ".padding(.horizontal, 16)",
                       ".mono(size: 12.5)", ".sans(size: 12.5)"] {
            XCTAssertTrue(strip.contains(metric), "Update the measurement for changed header geometry: \(metric)")
        }
        let files = ["UI/Components/PadzyTheme.swift", "UI/Components/TierCopy.swift",
                     "UI/MenuBar/MaxxerMath.swift", "UI/Burn/BurnCopy.swift"]
        let production = try files.map { try String(contentsOf: app.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        let output = try probe(production + "\n" + widthProbe)
        XCTAssertTrue(output.contains("PASS measured no-cost and cost headers at 212pt"), output)
        print(output)
    }

    private let widthProbe = #"""
    @main private enum Probe {
        static func main() {
            // Same fonts as Font.mono / Font.sans and the unchanged production geometry.
            let mono = NSFont(name: "DM Mono", size: 12.5)
                ?? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
            let sans = NSFont.systemFont(ofSize: 12.5)
            let available: CGFloat = 300 - 2 * 16 - 44 - 12
            func width(_ amount: String, _ caption: String) -> CGFloat {
                let text = NSMutableAttributedString(string: amount, attributes: [.font: mono])
                text.append(NSAttributedString(string: " " + caption, attributes: [.font: sans]))
                return text.size().width
            }
            let now = Date(timeIntervalSince1970: 1_793_178_000)
            for tokens in [325_000, 99_990_000, 999_900_000] {
                let costs: [Double?] = [nil, 9.68, 999_999.99]
                for cost in costs {
                    let goal = BurnGoal(unit: cost == nil ? .tokens : .usd, target: 100)
                    let day = BurnDay(day: now, valueUSD: cost, tokens: tokens, goal: goal, progress: 0.5)
                    let amount = BurnCopy.todayAmount(day)
                    let caption = BurnCopy.stripCaption(day)
                    let measured = width(amount, caption)
                    precondition(measured <= available, "Header would truncate: \(amount) \(caption): \(measured)")
                    if tokens == 325_000 && cost == nil {
                        precondition(amount + " " + caption == "325K new tokens today")
                    }
                    if cost == nil {
                        precondition(caption == "today")
                    } else {
                        precondition(caption == "on your plans today", "priced burn keeps its plan context")
                    }
                    print("MEASURE \(amount) \(caption): \(measured) <= \(available)")
                }
            }
            let long = BurnDay(day: now, valueUSD: nil, tokens: 999_900_000,
                goal: BurnGoal(unit: .tokens, target: 100), progress: 0.5)
            precondition(width(BurnCopy.todayAmount(long), BurnCopy.todayOnPlans) > available,
                "The old long caption must reproduce the clipped header")
            print("PASS measured no-cost and cost headers at 212pt")
        }
    }
    """#

    private let upgradeProbe = #"""
    @main private enum Probe {
        @MainActor static func main() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let source = root.appendingPathComponent("fixture.jsonl")
            let text = "{\"type\":\"assistant\",\"timestamp\":\"2026-10-28T09:00:00Z\","
                + "\"message\":{\"id\":\"fixture\",\"model\":\"claude-sonnet-4-5\","
                + "\"usage\":{\"input_tokens\":10,\"output_tokens\":20}}}\n"
            try Data(text.utf8).write(to: source)
            let log = LogSource(providerID: .claudeCode, url: source)
            let cache = root.appendingPathComponent("cache.plist")
            let calendar = Calendar(identifier: .gregorian)
            _ = await ClaudeJSONLParser(calendar: calendar, cacheURL: cache).parse(logSources: [log])
            let original = try Data(contentsOf: cache)
            let now = Date(timeIntervalSince1970: 1_793_178_000)
            let kinds = CommandLine.arguments.contains("--failure-only") ? ["failure"]
                : ["format", "schema", "missing-schema", "ordinary", "missing", "corrupt", "calendar"]
            for kind in kinds {
                var envelope = try PropertyListSerialization.propertyList(from: original, format: nil) as! [String: Any]
                if kind == "format" { envelope["version"] = 2; envelope["rawSize"] = nil }
                if kind == "schema" || kind == "failure" { envelope["parserSchemaVersion"] = 1 }
                if kind == "missing-schema" { envelope["parserSchemaVersion"] = nil }
                if kind == "calendar" { envelope["calendar"] = ["identifier": "different"] }
                if kind == "missing" {
                    try FileManager.default.removeItem(at: cache)
                } else if kind == "corrupt" {
                    try Data("bad cache".utf8).write(to: cache)
                } else {
                    try PropertyListSerialization.data(fromPropertyList: envelope, format: .binary, options: 0)
                        .write(to: cache)
                }
                let state = ParseCacheUpgradeState()
                let parser = ClaudeJSONLParser(calendar: calendar, cacheURL: cache, upgradeState: state)
                let provider = FixtureProvider(parser: parser, source: log, fails: kind == "failure")
                let upgraded = ["format", "schema", "missing-schema", "failure"].contains(kind)
                let engine = SyncEngine(
                    registry: ProviderRegistry(providers: [provider]), store: UsageStore(directory: root),
                    quotaSeriesStore: QuotaSeriesStore(directory: root),
                    agentSnapshotWriter: AgentSnapshotWriter(directory: root), watcher: FileWatcher(paths: []),
                    evaluateThresholds: { _ in
                        await MainActor.run {
                            precondition(state.isRefreshing == upgraded, "wrong upgrade state for \(kind)")
                            let line = SavedAgeCopy.refreshLine(dataAt: now.addingTimeInterval(-720), now: now,
                                updating: true, refreshingAfterUpdate: state.isRefreshing)
                            let expected = upgraded ? "Refreshing after update…" : "Updating…"
                            precondition(line == expected, line ?? "missing refresh line")
                        }
                    }, upgradeState: state
                )
                let result = await engine.refreshAll()
                if kind == "failure" {
                    precondition(result.first?.authStatus == .error, "provider must really fail after discarding cache")
                }
                precondition(!state.isRefreshing, "completion must clear the upgrade state")
                if kind == "failure" {
                    print("PASS provider failed after cache discard; upgrade state cleared")
                }
                precondition(SavedAgeCopy.refreshLine(dataAt: now, now: now, updating: false,
                    refreshingAfterUpdate: state.isRefreshing, completedAt: now) == "Updated just now")
            }
            // The Codex parser must report the same real mismatch, including older envelopes.
            let codexCache = root.appendingPathComponent("codex.plist")
            let legacy: [String: Any] = ["version": 2]
            try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
                .write(to: codexCache)
            let codexState = ParseCacheUpgradeState()
            _ = await CodexJSONLParser(cacheURL: codexCache, upgradeState: codexState).parse(logSources: [])
            precondition(codexState.isRefreshing, "Codex must report its discarded upgrade cache")
            let empty = SyncEngine(registry: ProviderRegistry(providers: []), store: UsageStore(directory: root),
                quotaSeriesStore: QuotaSeriesStore(directory: root),
                agentSnapshotWriter: AgentSnapshotWriter(directory: root),
                watcher: FileWatcher(paths: []), evaluateThresholds: { _ in }, upgradeState: codexState)
            _ = await empty.refreshAll()
            precondition(!codexState.isRefreshing, "empty refresh must clear the upgrade state")
            print("PASS upgrade, ordinary, missing, corrupt and calendar caches; completion")
        }
    }
    private actor FixtureProvider: UsageProvider {
        nonisolated let id: ProviderID = .claudeCode
        nonisolated let displayName = "fixture"
        nonisolated let capabilities: ProviderCapabilities = []
        let parser: ClaudeJSONLParser
        let source: LogSource
        let fails: Bool
        init(parser: ClaudeJSONLParser, source: LogSource, fails: Bool) {
            self.parser = parser; self.source = source; self.fails = fails
        }
        func detectAvailability() async -> ProviderAvailability { .installed }
        func authenticate() async throws -> AuthStatus { .authenticated }
        func fetchSnapshot() async throws -> ProviderSnapshot {
            _ = await parser.parse(logSources: [source])
            if fails { throw URLError(.cannotParseResponse) }
            return ProviderSnapshot(providerID: id, displayName: displayName, authStatus: .authenticated,
                todayUsage: .unavailable, weekUsage: .unavailable)
        }
    }
    """#

    func probe(_ program: String, arguments: [String] = []) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tokei-header-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("Probe.swift")
        try program.write(to: main, atomically: true, encoding: .utf8)
        let products = Bundle(for: DashboardViewModel.self).bundleURL.deletingLastPathComponent()
        let executable = folder.appendingPathComponent("probe")
        try run(["/usr/bin/swiftc", "-parse-as-library", "-F", products.path,
                 "-framework", "AIUsageDashboardCore", "-Xlinker", "-rpath", "-Xlinker", products.path,
                 main.path, "-o", executable.path], folder: folder)
        return try run([executable.path] + arguments, folder: folder)
    }

    @discardableResult
    private func run(_ arguments: [String], folder: URL) throws -> String {
        let output = folder.appendingPathComponent("output")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }
}

extension PopoverHeaderTests {
    @MainActor
    func testPopoverPresentationReadsLiveModelAcrossSilentAndVisibleRefreshes() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        let model = DashboardViewModel()
        func present(upgrade: Bool = false, completedAt: Date? = nil) -> PopoverFreshness {
            PopoverFreshness(viewModel: model, now: now, lowPower: false,
                refreshingAfterUpdate: upgrade, completedAt: completedAt)
        }
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Not updated yet")
        model.lastSyncedAt = now.addingTimeInterval(-720)
        XCTAssertTrue(present().isStale)
        XCTAssertEqual(present().line, "Updated 12 min ago")
        // Same presented model; a background update has no visible progress/completion.
        model.lastSyncedAt = now
        XCTAssertFalse(present().isStale)
        XCTAssertNil(present().line)
        model.isLoading = true
        XCTAssertEqual(present().line, "Updating…")
        XCTAssertEqual(present(upgrade: true).line, "Refreshing after update…")
        model.isLoading = false
        XCTAssertEqual(present(completedAt: now).line, "Updated just now")
        XCTAssertNil(present().line, "Reopening cannot reuse another presentation's completion")
    }

    func testSilentRefreshNeverShowsACompletionLine() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        for age in [0.0, 0.1, 4.9, 5, 60, 300] {
            XCTAssertNil(SavedAgeCopy.refreshLine(dataAt: now.addingTimeInterval(-age), now: now,
                updating: false, refreshingAfterUpdate: false), "Silent reading age \(age)")
        }
    }

    func testVisibleCompletionExpiresAtFiveSecondsWithoutSilentExtension() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        for seconds in [0.0, 4.9, 5, 8] {
            // A newer background reading must not restart a visible completion's clock.
            let line = SavedAgeCopy.refreshLine(dataAt: now.addingTimeInterval(seconds),
                now: now.addingTimeInterval(seconds), updating: false,
                refreshingAfterUpdate: false, completedAt: now)
            XCTAssertEqual(line, seconds < 5 ? "Updated just now" : nil)
        }
    }

    func testOpenPopoverKeepsFreshAgeHiddenAcrossRepeatedSilentRefreshes() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        var feedback = PopoverRefreshFeedback()
        var dataAt = now.addingTimeInterval(-60)
        for seconds in 0...600 {
            let clock = now.addingTimeInterval(Double(seconds))
            if seconds > 0 && seconds.isMultiple(of: 10) { dataAt = clock }
            feedback.observe(updating: false, refreshingAfterUpdate: false, now: clock)
            XCTAssertNil(feedback.completedAt)
            XCTAssertFalse(SavedAgeCopy.isStale(dataAt: dataAt, now: clock, refreshWindow: 300))
            XCTAssertNil(SavedAgeCopy.refreshLine(dataAt: dataAt, now: clock,
                updating: false, refreshingAfterUpdate: false, completedAt: feedback.completedAt),
                "An open popover must not invent stale age at t=\(seconds)")
        }
    }

    func testSilentRefreshHidesStaleAgeAndBrightensHeroWithoutCompletion() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        var feedback = PopoverRefreshFeedback()
        for seconds in [0.0, 2, 3, 6, 60, 120] {
            let clock = now.addingTimeInterval(seconds)
            let dataAt = now.addingTimeInterval(seconds < 3 ? -720 : 3)
            feedback.observe(updating: false, refreshingAfterUpdate: false, now: clock)
            XCTAssertNil(feedback.completedAt)
            XCTAssertEqual(SavedAgeCopy.isStale(dataAt: dataAt, now: clock, refreshWindow: 300), seconds < 3)
            XCTAssertEqual(SavedAgeCopy.refreshLine(dataAt: dataAt, now: clock,
                updating: false, refreshingAfterUpdate: false, completedAt: feedback.completedAt),
                seconds < 3 ? "Updated 12 min ago" : nil, "Silent transition at t=\(seconds)")
        }
    }

    func testOnlyProgressSeenInThisPopoverCanComplete() {
        let now = Date(timeIntervalSince1970: 1_793_178_000)
        for upgrade in [false, true] {
            var feedback = PopoverRefreshFeedback()
            feedback.observe(updating: !upgrade, refreshingAfterUpdate: upgrade, now: now)
            XCTAssertNil(feedback.completedAt)
            feedback.observe(updating: false, refreshingAfterUpdate: false, now: now)
            XCTAssertEqual(feedback.completedAt, now)
            for seconds in [0.0, 4.9, 5, 8] {
                let later = now.addingTimeInterval(seconds)
                feedback.observe(updating: false, refreshingAfterUpdate: false, now: later)
                XCTAssertEqual(feedback.completedAt, now, "Silent syncs cannot extend completion")
                XCTAssertEqual(SavedAgeCopy.refreshLine(dataAt: later, now: later,
                    updating: false, refreshingAfterUpdate: false, completedAt: feedback.completedAt),
                    seconds < 5 ? "Updated just now" : nil)
            }
            // Reopening forgets progress observed by the previous presentation.
            feedback = PopoverRefreshFeedback()
            feedback.observe(updating: false, refreshingAfterUpdate: false, now: now)
            XCTAssertNil(feedback.completedAt)
        }
    }
}

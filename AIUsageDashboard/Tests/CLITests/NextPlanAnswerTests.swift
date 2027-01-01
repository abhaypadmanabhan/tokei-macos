import XCTest
@testable import AIUsageDashboardCore

final class NextPlanAnswerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testReadyAnswerUsesTheCLIAdvice() throws {
        let saved = snapshot([plan(.codex, used: 38)])
        let text = try answer(saved)
        XCTAssertEqual(text, "Send the next task to Codex. Use this plan before unused capacity resets in 2 d.")
        let cli = RouteFormatting.render(RouteFormatting.output(saved, now: now))
        XCTAssertEqual(text, cli.components(separatedBy: "\n")[0])
    }

    func testStaleAnswerNeverNamesTheSavedWinner() throws {
        let text = try answer(snapshot([plan(.codex, used: 38)]), at: now.addingTimeInterval(3_600))
        XCTAssertEqual(text, "Plan readings are out of date. Refresh Tokei before routing work.")
        XCTAssertFalse(text.contains("Codex"))
    }

    func testNoPlansUsesTheExistingUnavailableWords() throws {
        XCTAssertEqual(try answer(snapshot([])),
                       "No fresh plan recommendation is available. Refresh Tokei before routing work.")
    }

    func testEveryPlanUsedUpUsesTheExistingExhaustedWords() throws {
        XCTAssertEqual(try answer(snapshot([plan(.codex, used: 100), plan(.claudeCode, used: 99)])),
                       "Avoid these plans until capacity resets.")
    }

    func testExcludedWinnerCannotAppearInTheAnswer() throws {
        let plans = [plan(.codex, used: 38), plan(.claudeCode, used: 50)]
        let saved = snapshot(plans, excluding: [.codex])
        let text = try answer(saved)
        XCTAssertTrue(text.hasPrefix("Send the next task to Claude Code."), text)
        XCTAssertFalse(text.contains("Codex"))
        XCTAssertEqual(try answer(snapshot(plans, excluding: [.codex, .claudeCode])),
                       "No fresh plan recommendation is available. Refresh Tokei before routing work.")
    }

    func testExpiredRowAndOldObservationsCannotBeRecommended() throws {
        let saved = snapshot([plan(.codex, used: 38, reset: 60)])
        XCTAssertFalse(try answer(saved, at: now.addingTimeInterval(61)).contains("Send the next task"))
        XCTAssertFalse(try answer(snapshot([plan(.codex, used: 38, age: 1_801)])).contains("Send the next task"))
    }

    func testMissingOrMalformedSnapshotUsesCLIAdviceWithoutWriting() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("snapshot.json")
        let reader = SnapshotReader(fileURL: file, now: { self.now }, appIsRunning: { false })
        let expected = "Tokei isn't running. No usage snapshot is available. Open it with: open -a Tokei"
        XCTAssertEqual(RouteFormatting.answer(reader: reader), expected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let malformed = Data("invalid JSON".utf8)
        try malformed.write(to: file)
        XCTAssertEqual(RouteFormatting.answer(reader: reader), expected)
        XCTAssertEqual(try Data(contentsOf: file), malformed)
    }

    private func answer(_ saved: AgentSnapshot, at date: Date? = nil) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let data = try AgentSnapshot.makeEncoder().encode(saved)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let reader = SnapshotReader(fileURL: file, now: { date ?? self.now }, appIsRunning: { nil })
        let result = RouteFormatting.answer(reader: reader)
        XCTAssertEqual(try Data(contentsOf: file), data, "The action must only read the saved decision")
        return result
    }

    private func snapshot(_ plans: [ProviderSnapshot], excluding: Set<ProviderID> = []) -> AgentSnapshot {
        AgentSnapshotWriter.buildSnapshot(from: plans, generatedAt: now, quotaSamples: [], excludedProviders: excluding)
    }

    private func plan(
        _ id: ProviderID, used: Double, reset: TimeInterval = 172_800, age: TimeInterval = 0
    ) -> ProviderSnapshot {
        ProviderSnapshot(providerID: id, displayName: id.rawValue, authStatus: .authenticated,
                         quotaWindows: [QuotaWindow(providerID: id, type: .weekly, used: used, limit: 100,
                                                     resetAt: now.addingTimeInterval(reset),
                                                     confidence: .providerReported,
                                                     source: "fixture", observedAt: now.addingTimeInterval(-age))],
                         todayUsage: .unavailable, weekUsage: .unavailable)
    }
}

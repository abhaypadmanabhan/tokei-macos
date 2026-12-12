import Foundation
import XCTest
import AIUsageDashboardCore

final class ConnectionsListTests: XCTestCase {
    func testAbsentAntigravitySnapshotDoesNotMakeItConnected() {
        let snapshots = [snapshot(.antigravity)]
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: snapshots, isInstalled: { _ in false }, isAdded: { _ in false }
        ), [])
    }

    func testAddedAbsentAgentIsListedAsNotInstalled() throws {
        let suite = "connections.added.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for id in ProviderID.allCases { AddAgentModel.remove(id, defaults: defaults) }
        AddAgentModel.add(.antigravity, defaults: defaults)
        let agent = snapshot(.antigravity)

        XCTAssertEqual(ConnectionsList.agents(
            snapshots: [agent], isInstalled: { _ in false },
            isAdded: { AddAgentModel.isAdded($0, defaults: defaults) }
        ), [.antigravity])
        let tier = ProviderCapabilityTier.classify(agent, installed: false)
        XCTAssertEqual(tier, .notInstalled)
        XCTAssertEqual(tier.label, "Not installed")
    }

    func testInstalledEmptySnapshotStillReadsDetectionOnly() {
        let agent = snapshot(.antigravity)
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: [agent], isInstalled: { _ in true }, isAdded: { _ in false }
        ), [.antigravity], "Detected agents remain manageable even when Show is off")
        let tier = ProviderCapabilityTier.classify(agent, installed: true)
        XCTAssertEqual(tier, .detectionOnly)
        XCTAssertEqual(tier.label, "Detection only")
    }

    func testInstalledClaudeCodexAndCursorKeepTheirOrderAndTiers() {
        let claude = snapshot(.claudeCode, today: TokenUsage(inputTokens: 100, confidence: .exact))
        let codex = snapshot(.codex, today: TokenUsage(inputTokens: 200, confidence: .localParsed))
        let cursor = snapshot(.cursor, warnings: [ProviderWarning(message: "Plan: Pro", level: .info)])
        let snapshots = [cursor, snapshot(.antigravity), codex, claude]
        let installed: Set<ProviderID> = [.claudeCode, .codex, .cursor]
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: snapshots, isInstalled: { installed.contains($0) }, isAdded: { _ in false }
        ), ProviderID.allCases.filter { installed.contains($0) })
        XCTAssertEqual(ProviderCapabilityTier.classify(claude, installed: true), .fullMetrics)
        XCTAssertEqual(ProviderCapabilityTier.classify(codex, installed: true), .fullMetrics)
        XCTAssertEqual(ProviderCapabilityTier.classify(cursor, installed: true), .planOnly)
    }

    func testAbsentAgentWithSavedMetricsStillReadsNotInstalled() {
        let agent = snapshot(.antigravity, today: TokenUsage(inputTokens: 100, confidence: .localParsed))
        XCTAssertEqual(ProviderCapabilityTier.classify(agent, installed: false), .notInstalled)
    }

    func testAntigravityCLIPathAloneCountsAsInstalled() throws {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: home) }
        XCTAssertFalse(AgentDetection.isInstalled(.antigravity, fileManager: manager, home: home))
        try manager.createDirectory(at: home.appendingPathComponent(".gemini/antigravity"),
                                    withIntermediateDirectories: true)
        XCTAssertTrue(AgentDetection.isInstalled(.antigravity, fileManager: manager, home: home))
    }

    private func snapshot(
        _ id: ProviderID, today: TokenUsage = .unavailable, warnings: [ProviderWarning] = []
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: id, displayName: id.rawValue, authStatus: .unknown,
            quotaWindows: [], todayUsage: today, weekUsage: .unavailable, warnings: warnings
        )
    }
}

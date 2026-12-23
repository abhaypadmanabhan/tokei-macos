import Foundation
import XCTest
import AIUsageDashboardCore

final class ConnectionsListTests: XCTestCase {
    func testPlanOnlyLabelReflectsLiveSwitchAndEncryptedSignIn() {
        let encrypted = ProviderWarning(message: CursorProvider.encryptedSignInWarning, level: .warning)
        let pool = ProviderWarning(message: SharedQuotaPool.superGrokNotice, level: .info)
        let superCursor = snapshot(.cursor, warnings: [encrypted, pool])
        for enabled: Bool? in [false, nil] {
            XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: superCursor, liveEnabled: enabled),
                           "Plan only until online is on")
        }
        XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: superCursor, liveEnabled: true),
                       "Encrypted sign-in · Grok family pool")
        let cursor = snapshot(.cursor, warnings: [encrypted])
        XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: cursor, liveEnabled: true), "Encrypted sign-in")
        for agent in [snapshot(.cursor), snapshot(.cursor, warnings: [pool]), snapshot(.grok, warnings: [encrypted])] {
            XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: agent, liveEnabled: true), "Plan only")
        }
        XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: nil, liveEnabled: true), "Plan only")
    }

    func testEncryptedWarningSuffixAndOtherCapabilityLabels() {
        let agent = snapshot(.cursor, warnings: [ProviderWarning(
            message: CursorProvider.encryptedSignInWarning
                + " Your Super plan uses the shared Grok family pool; turn on Grok usage to see it.", level: .warning
        ), ProviderWarning(message: SharedQuotaPool.superGrokNotice, level: .info)])
        XCTAssertEqual(ProviderCapabilityTier.planOnly.label(for: agent, liveEnabled: true),
                       "Encrypted sign-in · Grok family pool")
        for enabled: Bool? in [true, false, nil] {
            XCTAssertEqual(ProviderCapabilityTier.fullMetrics.label(for: agent, liveEnabled: enabled), "Full metrics")
            XCTAssertEqual(ProviderCapabilityTier.detectionOnly.label(for: agent, liveEnabled: enabled),
                           "Detection only")
            XCTAssertEqual(ProviderCapabilityTier.notInstalled.label(for: agent, liveEnabled: enabled), "Not installed")
        }
    }

    func testAbsentAntigravitySnapshotDoesNotMakeItConnected() {
        let snapshots = [snapshot(.antigravity, availability: .notInstalled)]
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: snapshots, isAdded: { _ in false }
        ), [])
    }

    func testAddedAbsentAgentIsListedAsNotInstalled() throws {
        let suite = "connections.added.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for id in ProviderID.allCases { AddAgentModel.remove(id, defaults: defaults) }
        AddAgentModel.add(.antigravity, defaults: defaults)
        let agent = snapshot(.antigravity, availability: .notInstalled)

        XCTAssertEqual(ConnectionsList.agents(
            snapshots: [agent],
            isAdded: { AddAgentModel.isAdded($0, defaults: defaults) }
        ), [.antigravity])
        let tier = ProviderCapabilityTier.classify(agent)
        XCTAssertEqual(tier, .notInstalled)
        XCTAssertEqual(tier.label, "Not installed")
    }

    func testInstalledEmptySnapshotStillReadsDetectionOnly() {
        let agent = snapshot(.antigravity)
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: [agent], isAdded: { _ in false }
        ), [.antigravity], "Detected agents remain manageable even when Show is off")
        let tier = ProviderCapabilityTier.classify(agent)
        XCTAssertEqual(tier, .detectionOnly)
        XCTAssertEqual(tier.label, "Detection only")
    }

    func testInstalledClaudeCodexAndCursorKeepTheirOrderAndTiers() {
        let claude = snapshot(.claudeCode, today: TokenUsage(inputTokens: 100, confidence: .exact))
        let codex = snapshot(.codex, today: TokenUsage(inputTokens: 200, confidence: .localParsed))
        let cursor = snapshot(.cursor, warnings: [ProviderWarning(message: "Plan: Pro", level: .info)])
        let snapshots = [cursor, snapshot(.antigravity, availability: .notInstalled), codex, claude]
        let installed: Set<ProviderID> = [.claudeCode, .codex, .cursor]
        XCTAssertEqual(ConnectionsList.agents(
            snapshots: snapshots, isAdded: { _ in false }
        ), ProviderID.allCases.filter { installed.contains($0) })
        XCTAssertEqual(ProviderCapabilityTier.classify(claude), .fullMetrics)
        XCTAssertEqual(ProviderCapabilityTier.classify(codex), .fullMetrics)
        XCTAssertEqual(ProviderCapabilityTier.classify(cursor), .planOnly)
    }

    func testAbsentAgentWithSavedMetricsStillReadsNotInstalled() {
        let agent = snapshot(
            .antigravity, availability: .notInstalled,
            today: TokenUsage(inputTokens: 100, confidence: .localParsed)
        )
        XCTAssertEqual(ProviderCapabilityTier.classify(agent), .notInstalled)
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

    func testCredentialsOnlyCursorIsListedWithoutLocalStateOrBeingAdded() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "connections.cursor.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "cursorNetworkUsageEnabled")
        let provider = CursorProvider(
            stateDatabaseURL: home.appendingPathComponent("state.vscdb"),
            limitsClient: CursorCLILimitsClient(environment: { ["CURSOR_API_KEY": "test-key"] }),
            userDefaults: defaults
        )
        XCTAssertFalse(AgentDetection.isInstalled(.cursor, home: home))
        let snapshots = await ProviderRegistry(providers: [provider]).snapshotAll()
        let agent = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(agent.availability, .installed)
        XCTAssertEqual(ConnectionsList.agents(snapshots: snapshots, isAdded: { _ in false }), [.cursor])
        XCTAssertEqual(ProviderCapabilityTier.classify(agent), .detectionOnly)
    }

    func testClaudeInCustomConfigFolderIsListedWithoutDefaultProjectsOrBeingAdded() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let custom = home.appendingPathComponent("custom-claude", isDirectory: true)
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        let provider = ClaudeCodeProvider(
            parser: ClaudeJSONLParser(), accounts: [], discoveryHome: home,
            environment: ["CLAUDE_CONFIG_DIR": custom.path]
        )
        XCTAssertFalse(AgentDetection.isInstalled(.claudeCode, home: home))
        let snapshots = await ProviderRegistry(providers: [provider]).snapshotAll()
        let agent = try XCTUnwrap(snapshots.first)
        XCTAssertEqual(agent.availability, .installed)
        XCTAssertEqual(ConnectionsList.agents(snapshots: snapshots, isAdded: { _ in false }), [.claudeCode])
    }

    private func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func snapshot(
        _ id: ProviderID, availability: ProviderAvailability = .installed,
        today: TokenUsage = .unavailable, warnings: [ProviderWarning] = []
    ) -> ProviderSnapshot {
        ProviderSnapshot(
            providerID: id, displayName: id.rawValue, authStatus: .unknown,
            quotaWindows: [], todayUsage: today, weekUsage: .unavailable, warnings: warnings,
            availability: availability
        )
    }
}

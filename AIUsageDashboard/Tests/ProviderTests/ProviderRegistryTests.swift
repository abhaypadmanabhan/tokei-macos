import XCTest
@testable import AIUsageDashboardCore

final class ProviderRegistryTests: XCTestCase {
    func testRegistryUsesDetectedAvailabilityOnSuccessfulSnapshots() async throws {
        for availability in [ProviderAvailability.installed, .notInstalled, .unknown] {
            let registry = ProviderRegistry(providers: [AvailabilityStub(availability: availability)])
            let snapshots = await registry.snapshotAll()
            XCTAssertEqual(try XCTUnwrap(snapshots.first).availability, availability)
        }
    }

    func testRegistryPreservesDetectedAvailabilityWhenFetchThrows() async throws {
        for availability in [ProviderAvailability.installed, .notInstalled, .unknown] {
            let registry = ProviderRegistry(providers: [AvailabilityStub(availability: availability, fails: true)])
            let snapshots = await registry.snapshotAll()
            let snapshot = try XCTUnwrap(snapshots.first)
            XCTAssertEqual(snapshot.availability, availability)
            XCTAssertEqual(snapshot.authStatus, .error)
        }
    }

    func testSnapshotDefaultsToInstalledForFixturesAndSavedSnapshots() {
        XCTAssertEqual(ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .unknown,
            todayUsage: .unavailable, weekUsage: .unavailable
        ).availability, .installed)
    }

    func testSnapshotCopiesKeepAvailabilityAndCarryForwardUsesLatestDetection() throws {
        let now = Date()
        let previous = ProviderSnapshot(
            providerID: .cursor, displayName: "Grok Build", authStatus: .authenticated,
            todayUsage: TokenUsage(inputTokens: 100, confidence: .exact), weekUsage: .unavailable,
            lastSyncedAt: now
        )
        for availability in [ProviderAvailability.notInstalled, .unknown] {
            let failure = ProviderSnapshot(
                providerID: .cursor, displayName: "Grok Build", authStatus: .error,
                todayUsage: .unavailable, weekUsage: .unavailable, availability: availability
            )
            let merged = SyncErrorCarryForward.merge(refreshed: [failure], previous: [previous], now: now)
            let carried = try XCTUnwrap(merged.first)
            XCTAssertEqual(carried.availability, availability)
            XCTAssertEqual(carried.todayUsage.totalTokens, 100)
            let aged = SavedSnapshotAging.expiringPastResets(carried, now: now)
            XCTAssertEqual(aged.availability, availability)
            XCTAssertEqual(aged.replacingQuota(windows: [], extraWarnings: []).availability, availability)
        }
    }

    func testDefaultCursorHasOnlineUsageClient() async throws {
        let providers = await ProviderRegistry.default().providers
        let cursor = try XCTUnwrap(providers.first { $0.id == .cursor })
        let client = try XCTUnwrap(Mirror(reflecting: cursor).children.first { $0.label == "usageClient" })
        XCTAssertFalse(Mirror(reflecting: client.value).children.isEmpty,
                       "Default Grok Build provider must have an online usage client")
    }

    func testDefaultProviderDataClientsAreWired() async {
        // Gemini has no supported subscription-quota source; injection is only for tests.
        let intentionallyAbsent: Set<String> = ["gemini.quotaClient"]
        var absent: Set<String> = []
        let providers = await ProviderRegistry.default().providers
        for provider in providers {
            for property in Mirror(reflecting: provider).children {
                guard let name = property.label else { continue }
                let typeName = String(reflecting: type(of: property.value))
                let isDataClient = typeName.contains("Client")
                    || ["client", "parser", "discoverer"].contains(where: name.lowercased().hasSuffix)
                guard isDataClient else { continue }
                let value = Mirror(reflecting: property.value)
                guard value.displayStyle == .optional, value.children.isEmpty else { continue }
                let key = "\(provider.id.rawValue).\(name)"
                absent.insert(key)
                XCTAssertTrue(intentionallyAbsent.contains(key), "Default provider data client is nil: \(key)")
            }
        }
        XCTAssertEqual(absent, intentionallyAbsent, "Keep the intentional-nil allowlist exact")
    }

    func testDefaultRegistryContainsEveryProviderExactlyOnce() async {
        let providers = await ProviderRegistry.default().providers
        XCTAssertEqual(providers.map(\.id).sorted { $0.rawValue < $1.rawValue },
                       ProviderID.allCases.sorted { $0.rawValue < $1.rawValue })
    }
}

private struct AvailabilityStub: UsageProvider {
    let id: ProviderID = .cursor
    let displayName = "Fixture"
    let capabilities: ProviderCapabilities = [.localLog]
    let availability: ProviderAvailability
    var fails = false

    func detectAvailability() async -> ProviderAvailability { availability }
    func authenticate() async throws -> AuthStatus { .unknown }
    func fetchSnapshot() async throws -> ProviderSnapshot {
        if fails { throw URLError(.cannotLoadFromNetwork) }
        return ProviderSnapshot(
            providerID: id, displayName: displayName, authStatus: .unknown,
            todayUsage: .unavailable, weekUsage: .unavailable
        )
    }
}

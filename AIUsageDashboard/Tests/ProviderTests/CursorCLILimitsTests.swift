import XCTest
@testable import AIUsageDashboardCore

final class CursorCLILimitsTests: XCTestCase {
    func testCLIQuotaMovesThroughProviderAndAgentSnapshot() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CursorLimitsFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let client = CursorCLILimitsClient(session: session, environment: { ["CURSOR_API_KEY": "test-key"] },
                                          now: { now })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "cursorNetworkUsageEnabled")
        let provider = CursorProvider(stateDatabaseURL: URL(fileURLWithPath: "/nonexistent"),
                                      usageClient: UnexpectedCursorUsageClient(),
                                      limitsClient: client, userDefaults: defaults)
        let snapshot = try await provider.fetchSnapshot()
        XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, .eligible)
        XCTAssertEqual(snapshot.quotaWindows.map(\.label), ["Auto", "API", "Total"])
        XCTAssertEqual(snapshot.quotaWindows.map(\.used), [12.5, 43, 100])
        XCTAssertEqual(snapshot.quotaWindows.map(\.resetAt),
                       Array(repeating: Date(timeIntervalSince1970: 1_802_592_000), count: 3))
        XCTAssertEqual(snapshot.quotaWindows.map(\.observedAt), Array(repeating: now, count: 3))
        let export = AgentSnapshotWriter.buildSnapshot(from: [snapshot], generatedAt: now, quotaSamples: [])
        XCTAssertEqual(export.providers.first?.windows.map(\.usedPercent), [12.5, 43, 100])
    }

    func testCLIQuotaFailuresPreserveMissingSessionStatus() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CursorLimitsFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let cases: [([String: String], AccountQuotaStatus)] = [
            ([:], .expiredCredentials),
            (["CURSOR_AUTH_TOKEN": "unsupported"], .expiredCredentials),
            (["CURSOR_AUTH_TOKEN": "unavailable"], .expiredCredentials)
        ]
        for (environment, expected) in cases {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "cursorNetworkUsageEnabled")
            let client = CursorCLILimitsClient(session: session, environment: { environment })
            let provider = CursorProvider(stateDatabaseURL: URL(fileURLWithPath: "/nonexistent"),
                                          usageClient: UnexpectedCursorUsageClient(),
                                          limitsClient: client, userDefaults: defaults)
            let snapshot = try await provider.fetchSnapshot()
            XCTAssertEqual(snapshot.accounts?.first?.quotaStatus, expected)
            XCTAssertTrue(snapshot.quotaWindows.isEmpty)
            let warnings = snapshot.warnings.filter { $0.level == .warning }
            XCTAssertEqual(warnings.count, environment.isEmpty ? 2 : 3)
            XCTAssertTrue(warnings.first?.message
                .hasPrefix("Grok Build local state database could not be read:") == true)
        }
    }

    func testMissingAndCustomEndpointAuthAreUnavailable() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedCursorRequestProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        for environment in [[:], ["CURSOR_API_ENDPOINT": "https://different.test", "CURSOR_API_KEY": "test-key"]] {
            let client = CursorCLILimitsClient(session: session, environment: { environment })
            guard case .signInRequired = await client.fetch() else {
                return XCTFail("Expected the CLI sign-in message")
            }
        }
    }
}

final class CursorLimitsFixtureProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "api2.cursor.sh", request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Cookie") == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let authorization = request.value(forHTTPHeaderField: "Authorization")
        let responseBody: String
        var statusCode = 200
        switch url.path {
        case "/auth/exchange_user_api_key" where authorization == "Bearer test-key":
            responseBody = #"{"accessToken":"test-access"}"#
        case "/aiserver.v1.DashboardService/GetCurrentPeriodUsage" where authorization == "Bearer unsupported":
            responseBody = "{}"
        case "/aiserver.v1.DashboardService/GetCurrentPeriodUsage" where authorization == "Bearer test-access":
            XCTAssertEqual(request.value(forHTTPHeaderField: "connect-protocol-version"), "1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-cursor-client-type"), "cli")
            responseBody = """
                {"billingCycleStart":1800000000000,"billingCycleEnd":"1802592000000",
                 "planUsage":{"autoPercentUsed":12.5,"apiPercentUsed":43,"totalPercentUsed":102}}
                """
        case "/aiserver.v1.DashboardService/GetCurrentPeriodUsage" where authorization == "Bearer rejected":
            responseBody = "{}"
            statusCode = 401
        case "/aiserver.v1.DashboardService/GetCurrentPeriodUsage"
            where authorization == "Bearer unavailable":
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        default:
            XCTFail("Unexpected Grok Build CLI fixture request")
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let response = HTTPURLResponse(
            url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil
        ) else {
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class UnexpectedCursorRequestProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTFail("Unexpected Grok Build HTTP request")
        client?.urlProtocol(self, didFailWithError: URLError(.badURL))
    }
    override func stopLoading() {}
}

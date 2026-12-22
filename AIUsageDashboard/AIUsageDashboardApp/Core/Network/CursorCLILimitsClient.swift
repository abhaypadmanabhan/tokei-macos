import Foundation

/// Cursor's CLI-authenticated subscriptions endpoint. T3 Code's MIT notice is
/// retained in THIRD_PARTY_NOTICES.md.
public actor CursorCLILimitsClient {
    private static let endpoint = "https://api2.cursor.sh"
    private static let usagePath = "/aiserver.v1.DashboardService/GetCurrentPeriodUsage"
    private let session: URLSession
    private let environment: @Sendable () -> [String: String]
    private let now: @Sendable () -> Date

    public init(
        session: URLSession? = nil,
        environment: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session ?? UsageHTTPSession.shared
        self.environment = environment
        self.now = now
    }

    enum Reading {
        case signInRequired
        case unsupported
        case unavailable
        case available([QuotaWindow])
    }

    func hasCredentials() -> Bool {
        let credentials = credentials()
        return credentials.token != nil || credentials.apiKey != nil
    }

    func fetch() async -> Reading {
        let (token, apiKey) = credentials()
        do {
            let credential: String
            if let token {
                credential = token
            } else if let apiKey {
                let data = try await post("/auth/exchange_user_api_key", credential: apiKey)
                struct Exchange: Decodable { let accessToken: String }
                guard let exchanged = nonempty(try JSONDecoder().decode(Exchange.self, from: data).accessToken) else {
                    return .signInRequired
                }
                credential = exchanged
            } else {
                return .signInRequired
            }
            let data = try await post(Self.usagePath, credential: credential)
            let response = try JSONDecoder().decode(CursorCLILimitsResponse.self, from: data)
            let windows = response.windows(observedAt: now())
            return windows.isEmpty ? .unsupported : .available(windows)
        } catch CursorUsageError.httpStatus(let code) where code == 401 || code == 403 {
            return .signInRequired
        } catch {
            return .unavailable
        }
    }

    private func credentials() -> (token: String?, apiKey: String?) {
        let environment = environment()
        let endpoint = nonempty(environment["CURSOR_API_ENDPOINT"])
        guard endpoint == nil || endpoint == Self.endpoint || endpoint == Self.endpoint + "/" else {
            return (nil, nil)
        }
        return (nonempty(environment["CURSOR_AUTH_TOKEN"]), nonempty(environment["CURSOR_API_KEY"]))
    }

    private func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private func post(_ path: String, credential: String) async throws -> Data {
        guard let url = URL(string: Self.endpoint + path) else { throw CursorUsageError.unexpectedResponse }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        if path == Self.usagePath {
            request.setValue("1", forHTTPHeaderField: "connect-protocol-version")
            request.setValue("cli", forHTTPHeaderField: "x-cursor-client-type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CursorUsageError.unexpectedResponse }
        guard (200..<300).contains(http.statusCode) else { throw CursorUsageError.httpStatus(http.statusCode) }
        return data
    }
}

private struct CursorCLILimitsResponse: Decodable {
    struct Plan: Decodable {
        let totalPercentUsed: Double?
        let autoPercentUsed: Double?
        let apiPercentUsed: Double?
    }

    struct Milliseconds: Decodable {
        let value: Double?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            value = (try? container.decode(Double.self))
                ?? (try? container.decode(String.self)).flatMap(Double.init)
        }
    }

    let billingCycleStart: Milliseconds?
    let billingCycleEnd: Milliseconds?
    let planUsage: Plan?

    func windows(observedAt: Date) -> [QuotaWindow] {
        guard let planUsage else { return [] }
        let end = billingCycleEnd?.value
        let reset = end.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0 / 1_000) : nil }
        let duration: TimeInterval? = if let end, reset != nil, let start = billingCycleStart?.value,
                                        start.isFinite, start > 0, end > start {
            ((end - start) / 60_000).rounded() * 60
        } else {
            nil
        }
        let values = [
            ("autoPercentUsed", "Auto", planUsage.autoPercentUsed),
            ("apiPercentUsed", "API", planUsage.apiPercentUsed),
            ("totalPercentUsed", "Total", planUsage.totalPercentUsed)
        ]
        return values.compactMap { key, label, percent in
            guard let percent, percent.isFinite else { return nil }
            return QuotaWindow(providerID: .cursor, type: .monthly, used: min(100, max(0, percent)),
                               limit: 100, resetAt: reset, confidence: .providerReported, source: "Grok Build CLI",
                               label: label, bucketKey: key, observedAt: observedAt, windowDuration: duration)
        }
    }
}

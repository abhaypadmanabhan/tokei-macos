import Foundation
import CoreFoundation
import Darwin

// The `tokei` target compiles Core/Agent/AgentSnapshot.swift directly and does NOT link
// the Core framework (it must stay standalone). The AIUsageDashboardCoreTests bundle
// compiles this file too, but gets the same shapes from the framework — so the import is
// gated on a flag set only on that bundle's copy (see project.yml `sources`). Do not
// switch this to `canImport`: the framework is on the tool target's implicit search path
// whenever it happens to have been built, which would make the tool link Core sometimes.
#if TOKEI_CLI_TESTS
import AIUsageDashboardCore
#endif

/// Minimal stdio MCP server (issue #57). Speaks newline-delimited JSON-RPC 2.0 over
/// stdin/stdout — the stdio transport every major client supports without caveats.
///
/// Deliberately dependency-free: read-only and no network, so pulling in the MCP
/// Swift SDK (and a build-time package fetch) buys nothing. Three tools, to keep
/// an agent's context cost low:
///   • `get_usage`                → full snapshot
///   • `get_route_recommendation` → recommendation object only
///   • `get_burn_opportunities`   → expiring flat-rate plan capacity
///
/// Protocol messages are line-delimited JSON; logs/diagnostics go to stderr so they
/// never corrupt the protocol stream on stdout.
final class MCPServer {
    static let protocolVersion = "2025-06-18"
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    private(set) var negotiatedVersion = MCPServer.protocolVersion
    static let serverName = "tokei"
    static let oversizedFrameMessage = "Invalid Request: frame exceeds 1048576 bytes."
    private static let maximumDiagnosticNameBytes = 128

    enum ToolName: String {
        case burnOpportunities = "get_burn_opportunities"
        case usage = "get_usage"
        case routeRecommendation = "get_route_recommendation"
        case route = "get_route"
    }

    let reader: SnapshotReader
    let version: String
    /// Every protocol frame is written here. Defaults to stdout; tests inject a capture
    /// so the *framing* (JSON-RPC envelope + the newline delimiter) is asserted rather
    /// than re-implemented. `version` has no default because `TokeiCLI.version` lives in
    /// main.swift, which is deliberately excluded from the test bundle.
    let output: (Data) -> Void

    init(
        reader: SnapshotReader = SnapshotReader(),
        version: String,
        output: @escaping (Data) -> Void = MCPServer.writeStandardOutput
    ) {
        self.reader = reader
        self.version = version
        self.output = output
    }

    /// Runs the bounded production transport over stdin.
    func run() {
        var frameReader = MCPFrameReader(fileHandle: .standardInput)
        run(frameReader: &frameReader)
    }

    /// Injected line transport retained for focused protocol-loop tests.
    func run(nextLine: () -> String?) {
        while let line = nextLine() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            handle(line: trimmed)
        }
    }

    func run(frameReader: inout MCPFrameReader) {
        while let frame = frameReader.nextFrame() {
            switch frame {
            case let .data(data):
                guard let line = String(data: data, encoding: .utf8) else {
                    send(errorResponse(id: nil, code: -32700, message: "Parse error"))
                    continue
                }
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { handle(line: trimmed) }
            case .oversized:
                send(errorResponse(id: nil, code: -32600, message: Self.oversizedFrameMessage))
            }
        }
    }

    // MARK: - Dispatch

    func handle(line: String) {
        switch parseRequest(line) {
        case let .valid(request):
            dispatch(request)
        case let .invalid(id, code, message):
            send(errorResponse(id: id, code: code, message: message))
        }
    }

    private struct Request {
        let object: [String: Any]
        let id: Any?
        let method: String
        let isNotification: Bool
    }

    private enum RequestParsing {
        case valid(Request)
        case invalid(id: Any?, code: Int, message: String)
    }

    private func parseRequest(_ line: String) -> RequestParsing {
        guard let data = line.data(using: .utf8) else {
            return .invalid(id: nil, code: -32700, message: "Parse error")
        }

        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            return .invalid(id: nil, code: -32700, message: "Parse error")
        }

        // Syntax and envelope validity are separate JSON-RPC layers. A scalar, array,
        // or malformed request object is valid JSON, so it is -32600 rather than -32700.
        guard let object = value as? [String: Any] else {
            return .invalid(id: nil, code: -32600, message: "Invalid Request")
        }

        let hasID = object.keys.contains("id")
        let candidateID = object["id"]
        let validID = !hasID || Self.isValidID(candidateID)
        let responseID = hasID && validID ? candidateID : nil

        guard object["jsonrpc"] as? String == "2.0",
              validID,
              let method = object["method"] as? String
        else {
            return .invalid(id: responseID, code: -32600, message: "Invalid Request")
        }

        // A valid message without an `id` is a notification: process it but never reply.
        return .valid(Request(
            object: object,
            id: responseID,
            method: method,
            isNotification: !hasID
        ))
    }

    private func dispatch(_ request: Request) {
        switch request.method {
        case "initialize":
            respond(id: request.id, result: initializeResult(params: request.object["params"]))
        case "notifications/initialized", "notifications/cancelled":
            respond(id: request.id, result: [:])
        case "ping":
            respond(id: request.id, result: [:])
        case "tools/list":
            respond(id: request.id, result: ["tools": toolDefinitions()])
        case "tools/call":
            switch validateToolCall(params: request.object["params"]) {
            case let .valid(name, provider, summary):
                respond(id: request.id, result: toolCallResult(name: name, provider: provider, summary: summary))
            case let .invalid(message):
                if !request.isNotification {
                    send(errorResponse(id: request.id, code: -32602, message: message))
                }
            }
        default:
            if !request.isNotification {
                send(errorResponse(
                    id: request.id,
                    code: -32601,
                    message: "Method not found: \(Self.boundedDiagnosticName(request.method))"
                ))
            }
        }
    }

    private static func boundedDiagnosticName(_ name: String) -> String {
        var bytes = Array(name.utf8.prefix(maximumDiagnosticNameBytes))
        while !bytes.isEmpty {
            if let bounded = String(bytes: bytes, encoding: .utf8) {
                return bounded
            }
            bytes.removeLast()
        }
        return ""
    }

    private static func isValidID(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is NSNull || value is String { return true }
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID()
    }

    // MARK: - initialize

    private func initializeResult(params: Any?) -> [String: Any] {
        let requested = (params as? [String: Any])?["protocolVersion"] as? String
        negotiatedVersion = requested.flatMap { Self.supportedVersions.contains($0) ? $0 : nil }
            ?? Self.protocolVersion
        return [
            "protocolVersion": negotiatedVersion,
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": Self.serverName, "version": version],
            "instructions": Self.instructions
        ]
    }

    // MARK: - tools/list

    private func filtered(_ snapshot: AgentSnapshot, provider: String?) -> AgentSnapshot {
        guard let provider else { return snapshot }
        return AgentSnapshot(schemaVersion: snapshot.schemaVersion, generatedAt: snapshot.generatedAt,
                             providers: snapshot.providers.filter { $0.id == provider },
                             aggregateUtilizationPercent: nil, recommendation: nil,
                             stale: snapshot.stale, ageSeconds: snapshot.ageSeconds,
                             burn: snapshot.burn.map { AgentBurn(expiring: $0.expiring.filter { $0.provider == provider }) },
                             route: snapshot.route.map { AgentRoute(generatedAt: $0.generatedAt,
                                                                   rows: $0.rows.filter { $0.provider == provider },
                                                                   unknown: $0.unknown.filter { $0.provider == provider },
                                                                   goingToWaste: $0.goingToWaste?.filter { $0.provider == provider }) })
    }

    // MARK: - tools/call

    private enum ToolCallValidation {
        case valid(ToolName, provider: String?, summary: Bool)
        case invalid(String)
    }

    private func validateToolCall(params: Any?) -> ToolCallValidation {
        guard let params = params as? [String: Any] else {
            return .invalid("Invalid tools/call params: expected an object.")
        }
        guard let name = params["name"] as? String else {
            return .invalid("Missing tool name.")
        }
        guard let tool = ToolName(rawValue: name) else {
            return .invalid("Unknown tool: \(Self.boundedDiagnosticName(name))")
        }
        let arguments: [String: Any]
        if let value = params["arguments"] {
            guard let object = value as? [String: Any] else { return .invalid("Arguments must be an object.") }
            arguments = object
        } else {
            arguments = [:]
        }
        let allowed: Set<String> = tool == .usage ? ["provider", "detail"] : tool == .route ? ["for"] : []
        guard Set(arguments.keys).isSubset(of: allowed) else {
            return .invalid("Unknown tool argument.")
        }
        var provider: String?
        if let value = arguments["provider"] {
            guard let name = value as? String, SnapshotReader.providerIDs.contains(name) else {
                return .invalid("Unknown provider.")
            }
            provider = name
        }
        if let value = arguments["for"] {
            guard let name = value as? String, SnapshotReader.providerIDs.contains(name) else {
                return .invalid("Unknown agent; use a provider ID.")
            }
            provider = name
        }
        if let detail = arguments["detail"], detail as? String != "summary" {
            return .invalid("Unknown detail; use summary or omit detail for the full snapshot.")
        }
        return .valid(tool, provider: provider, summary: arguments["detail"] != nil)
    }

    private func toolCallResult(name: ToolName, provider: String?, summary: Bool) -> [String: Any] {
        do {
            let snapshot = try reader.read()
            switch name {
            case .usage:
                let selected = filtered(snapshot, provider: provider)
                let text = try summary ? summaryText(selected) : encode(selected)
                return textContent(text, warning: staleWarning(snapshot))
            case .burnOpportunities:
                return textContent(try burnText(snapshot), warning: staleWarning(snapshot))
            case .routeRecommendation:
                return textContent(try recommendationText(snapshot), warning: staleWarning(snapshot))
            case .route:
                return textContent(try encode(RouteFormatting.output(snapshot, now: reader.now(), provider: provider)))
            }
        } catch let error as SnapshotReadError {
            if name == .route {
                return textContent("No usage snapshot is available. Launch Tokei and retry.", isError: true)
            }
            return textContent(error.message, isError: true)
        } catch {
            return textContent("tokei: \(error.localizedDescription)", isError: true)
        }
    }

}

// MARK: - Tool output

private extension MCPServer {
    struct RoutePayload: Encodable {
        let generatedAt: Date
        let ageSeconds: Int?
        let stale: Bool
        let routeTo: String?
        let avoid: [String]
        let reason: String
        let target: AgentRecommendationTarget?
        let avoidAccounts: [AgentAccountReference]?
        let validUntil: Date?
    }

    /// Keep content[0] machine-parseable JSON; the optional second block is for models.
    func staleWarning(_ snapshot: AgentSnapshot) -> String? {
        guard snapshot.stale == true else { return nil }
        let age = snapshot.ageSeconds.map(StatusFormatting.humanAge(seconds:)) ?? "unknown age"
        return "⚠︎ Tokei data is stale (\(age) old); the app may not be running. Values may be outdated."
    }

    struct UsageSummary: Encodable {
        let schemaVersion: Int
        let generatedAt: Date
        let stale: Bool
        let ageSeconds: Int?
        let providers: [ProviderSummary]
    }

    struct ProviderSummary: Encodable {
        let id: String
        let summary: String
    }

    func summaryText(_ snapshot: AgentSnapshot) throws -> String {
        let rows = snapshot.providers.map { provider in
            let windows = provider.windows.filter { $0.type != "credits" }.map { window in
                let age = window.observedAt.map { ", observed \(AgentSnapshot.compactDuration(max(0, reader.now().timeIntervalSince($0)))) ago" } ?? ", reading age unknown"
                return "\(window.label ?? window.type) \(String(format: "%.0f", window.usedPercent))% used (\(window.confidence)\(age))"
            }.joined(separator: "; ")
            let cacheReads = provider.cacheReadTokensToday.flatMap { $0 > 0 ? " (+\($0) cache reads)" : nil } ?? ""
            let tokens = provider.tokensToday.map { "; \($0) tokens today\(cacheReads)" } ?? ""
            return ProviderSummary(id: provider.id,
                                   summary: "\(provider.displayName): \(windows.isEmpty ? "quota unavailable" : windows)\(tokens)")
        }
        return try encode(UsageSummary(schemaVersion: snapshot.schemaVersion, generatedAt: snapshot.generatedAt,
                                       stale: snapshot.stale == true, ageSeconds: snapshot.ageSeconds, providers: rows))
    }

    struct BurnOpportunity: Encodable {
        let window: AgentBurnWindow
        let advice: String
        private enum CodingKeys: String, CodingKey { case advice }
        func encode(to encoder: Encoder) throws {
            try window.encode(to: encoder)
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(advice, forKey: .advice)
        }
    }

    struct BurnPayload: Encodable {
        let available: Bool
        let generatedAt: Date
        let stale: Bool
        let expiring: [BurnOpportunity]
    }

    func burnText(_ snapshot: AgentSnapshot) throws -> String {
        let now = reader.now()
        let stale = snapshot.stale == true || snapshot.generatedAt > now.addingTimeInterval(60)
        let windows = stale ? [] : snapshot.burn?.opportunities(asOf: now) ?? []
        return try encode(BurnPayload(available: snapshot.burn != nil, generatedAt: snapshot.generatedAt, stale: stale,
                                      expiring: windows.map { BurnOpportunity(window: $0, advice: $0.advice(asOf: now)) }))
    }

    func recommendationText(_ snapshot: AgentSnapshot) throws -> String {
        let recommendation = snapshot.recommendation
        let decisionExpired = recommendation?.validUntil.map { reader.now() > $0 } ?? false
        return try encode(RoutePayload(
            generatedAt: snapshot.generatedAt,
            ageSeconds: snapshot.ageSeconds,
            stale: snapshot.stale == true || decisionExpired,
            routeTo: recommendation?.routeTo,
            avoid: recommendation?.avoid ?? [],
            reason: recommendation?.plainReason
                ?? "No routing recommendation available (not enough providers reported live quota).",
            target: recommendation?.target,
            avoidAccounts: recommendation?.avoidAccounts,
            validUntil: recommendation?.validUntil
        ))
    }

    func encode<T: Encodable>(_ value: T) throws -> String {
        let data = try AgentSnapshot.makeEncoder().encode(value)
        guard let text = String(bytes: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(
                value,
                EncodingError.Context(codingPath: [], debugDescription: "Encoded data is not valid UTF-8")
            )
        }
        return text
    }

    func textContent(
        _ text: String,
        isError: Bool = false,
        warning: String? = nil
    ) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        if let warning {
            content.append(["type": "text", "text": warning])
        }
        var result: [String: Any] = ["content": content, "isError": isError]
        if negotiatedVersion == Self.protocolVersion, !isError,
           let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
            result["structuredContent"] = object
        }
        return result
    }
}

// MARK: - JSON-RPC framing

private extension MCPServer {
    func respond(id: Any?, result: [String: Any]) {
        guard let id else { return } // notification — no reply
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func errorResponse(id: Any?, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]
    }

    func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        var line = data
        line.append(0x0A) // newline-delimited transport
        output(line)
    }
}

private extension MCPServer {
    static func writeStandardOutput(_ data: Data) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(STDOUT_FILENO, base.advanced(by: offset), bytes.count - offset)
                if count > 0 { offset += count } else if count < 0, errno == EINTR { continue } else {
                    exit(errno == EPIPE ? 0 : 74)
                }
            }
        }
    }
}

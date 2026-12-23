import Foundation
import CoreFoundation

extension MCPServer {
    /// MCP clients surface this to the model once at connect time, so the trigger and
    /// trust rules persist for the session instead of depending on per-tool descriptions.
    private static let legacyInstructions = """
        Tokei reports how much quota is left across the AI coding tools on this Mac \
        (Claude Code, Codex, Grok Build, Cline, Gemini, Antigravity, Copilot, opencode).

        When to call, without being asked:
        • BEFORE spawning, delegating to, or orchestrating another coding agent or \
        subagent — check where there is room, then pick the target.
        • BEFORE starting a long, parallel, or fan-out job that will consume a \
        provider's quota.
        • When the user asks what they have left, what a plan is worth, or which \
        tool to use for a task.

        Routing work to a provider that is about to hit its limit wastes the run and \
        the user's money. Check first, then choose.

        Reading the result:
        • Treat any provider at or above 85% utilization as unavailable; prefer the \
        least-utilized one that reported real quota.
        • `confidence: official` is provider-reported. Never treat `local_estimate` \
        or `unavailable` as a hard limit — they are floors, not ceilings.
        • A low number you do not trust is NOT free capacity. A stale or estimated 0% \
        means "no reading", not "wide open" — absence of data is not headroom.
        • `observedAt` on a window is when that reading was taken. The top-level \
        `stale` flag is a different thing: it only says how long ago Tokei wrote the \
        file, so `stale: false` can still contain hour-old numbers. Judge freshness \
        per window.
        • `accounts[].accountID` is the opaque, provider-scoped identity. For known \
        identities it is stable across machines. `accounts[].id` is only a legacy \
        local locator; never join accounts on it.
        • To act on `recommendation.target.selector.env`, pass that map as the \
        environment argument to the process API. Never concatenate selector values \
        into a shell string.
        • Feature-detect `accountID` and `target`. An older helper in front of a newer \
        app is a lossy proxy even though both snapshots use schema version 1.
        • `quota.status` is `eligible`, `expiredCredentials`, `cooldown`, `disabled`, \
        `requestFailed`, `noQuotaSource`, or `unknown`. Only `eligible` publishes \
        positive headroom and a bounded `validUntil` decision.
        • If `stale` is true, Tokei may not be running or the recommendation expired. \
        Say so instead of presenting the numbers as current.

        Before optional, batch or exploratory work, check `get_burn_opportunities` and \
        use expiring flat-rate plan capacity first. Check the account's other limits too. \
        Never spend credits or paid overage to burn capacity.

        Read-only. No network, no credentials, no other application's data.
        """

    static let routeInstructions = """
        Before delegating or starting a long task, call get_route for ranked flat-rate plans. \
        Set for to check one provider. For parallel tasks set workers, match parallel.rowIDs to rows, \
        verify each account and queue unassigned work. Recheck before validUntil expires. \
        Avoid unknown, stale or avoid rows. Never use credits or paid overage.
        """

    static let instructions = legacyInstructions + "\n\n" + routeInstructions
}

extension MCPServer {
    private static var emptyInput: [String: Any] {
        ["type": "object", "properties": [String: Any](), "additionalProperties": false]
    }

    private static var routeInput: [String: Any] {
        var routeInput = emptyInput
        routeInput["properties"] = [
            "for": ["type": "string", "enum": SnapshotReader.providerIDs.sorted()],
            "workers": ["type": "integer", "minimum": workerRange.lowerBound, "maximum": workerRange.upperBound]
        ] as [String: Any]
        return routeInput
    }

    func toolDefinitions() -> [[String: Any]] {
        let emptyInput = Self.emptyInput
        var usageInput = emptyInput
        usageInput["properties"] = [
            "provider": ["type": "string", "enum": SnapshotReader.providerIDs.sorted()],
            "detail": ["type": "string", "enum": ["summary"]]
        ]
        let definitions: [[String: Any]] = [
            [
                "name": ToolName.usage.rawValue,
                // Trigger first, payload second: an agent decides whether to call from the
                // opening clause, so "when" has to lead. Same reason `instructions` exists.
                "description": "Call when you need the full quota picture across the user's AI "
                    + "coding tools rather than a single routing verdict — to report what they "
                    + "have left, to size a job against the current window, or to compare two "
                    + "specific providers. Returns per-provider quota windows (used %, reset "
                    + "time, confidence, source), aggregate utilization, token counts, and "
                    + "timestamps. Includes a `stale` flag when the data is old or Tokei isn't "
                    + "running. Set detail to summary for one short line per provider; omit it for the full schema. " + Self.accountContract + " Read-only; no network or credentials.",
                "inputSchema": usageInput
            ],
            [
                "name": ToolName.routeRecommendation.rawValue,
                "description": "Call this BEFORE you spawn, delegate to, or orchestrate another "
                    + "coding agent or subagent, and before any long, parallel, or fan-out run "
                    + "that will consume a provider's quota — routing work to a provider about "
                    + "to hit its limit wastes the run. Returns which provider to route new work "
                    + "to (least-utilized), which to avoid (at or over 85% of a limit), and the "
                    + "reason, with generatedAt, ageSeconds, validUntil, and stale metadata. "
                    + Self.accountContract + " Cheap and read-only: prefer calling it over guessing.",
                "inputSchema": emptyInput
            ],
            [
                "name": ToolName.burnOpportunities.rawValue,
                "description": "Before optional, batch or exploratory work, find fresh flat-rate plan windows "
                    + "that reset soon with unused capacity. Spend these first, within the account's other limits. "
                    + "Never spend credits or paid overage. Returns expiring windows soonest first and plain advice.",
                "inputSchema": emptyInput
            ],
            [
                "name": ToolName.route.rawValue,
                "description": "Which plan should the next task go to. Returns ranked flat-rate plans, one advice line "
                    + "and going_to_waste windows from the morning briefing. "
                    + "Use for with a provider ID to check one agent. Unknown readings are withheld and nearly exhausted plans say avoid. "
                    + "Set workers to get parallel.rowIDs referencing ready rows in this response, one per provider. "
                    + "Queue parallel.unassigned tasks. No reservation. Verify the account before launch. "
                    + "Only short plain labels are returned; no account paths or selectors.",
                "inputSchema": Self.routeInput
            ]
        ]
        return annotated(definitions)
    }

    private func annotated(_ definitions: [[String: Any]]) -> [[String: Any]] {
        var definitions = definitions
        for index in definitions.indices {
            let usage = index == 0
            definitions[index]["title"] = ["Usage and quota", "Route recommendation", "Use it or lose it", "Which plan next"][index]
            definitions[index]["annotations"] = ["readOnlyHint": true, "idempotentHint": true, "openWorldHint": false]
            if negotiatedVersion == Self.protocolVersion {
                if index == 3 {
                    definitions[index]["outputSchema"] = [
                        "type": "object",
                        "required": ["generatedAt", "stale", "status", "rows", "unknown", "advice", "going_to_waste"],
                        "properties": ["generatedAt": ["type": "string", "format": "date-time"], "stale": ["type": "boolean"],
                                       "status": ["type": "string"], "rows": ["type": "array", "items": ["type": "object"]],
                                       "unknown": ["type": "array", "items": ["type": "object"]],
                                       "parallel": ["type": "object", "required": ["rowIDs", "unassigned"],
                                                    "properties": [
                                                        "rowIDs": ["type": "array", "items": ["type": "string"]],
                                                        "unassigned": ["type": "integer", "minimum": 0]]],
                                       "advice": ["type": "string"],
                                       "going_to_waste": ["type": "array", "items": ["type": "object"]]]]
                } else {
                    definitions[index]["outputSchema"] = index == 2
                    ? ["type": "object", "required": ["generatedAt", "stale", "expiring"],
                       "properties": ["generatedAt": ["type": "string", "format": "date-time"],
                                      "stale": ["type": "boolean"],
                                      "expiring": ["type": "array", "items": ["type": "object"]]]]
                    : outputSchema(usage: usage)
                }
            }
        }
        return definitions
    }

    private static let accountContract = "Accounts use `accountID`, an opaque provider-scoped "
        + "identity that is stable across machines for known identities; `accounts[].id` is a "
        + "legacy locator; feature-detect `accountID` and `target`. An older helper in front of "
        + "a newer app is a lossy proxy. Pass `recommendation.target.selector.env` as the "
        + "environment map to the process API; never concatenate it into a shell string. "
        + "`quota.status` is `eligible`, `expiredCredentials`, `cooldown`, `disabled`, "
        + "`requestFailed`, `noQuotaSource`, or `unknown`; only `eligible` is positive headroom."

    private func outputSchema(usage: Bool) -> [String: Any] {
        if usage {
            return ["type": "object", "required": ["schemaVersion", "generatedAt", "providers"],
                    "properties": ["schemaVersion": ["type": "integer"],
                                   "generatedAt": ["type": "string", "format": "date-time"],
                                   "providers": ["type": "array", "items": ["type": "object"]]]]
        }
        return ["type": "object", "required": ["generatedAt", "stale", "avoid", "reason"],
                "properties": ["generatedAt": ["type": "string", "format": "date-time"],
                               "stale": ["type": "boolean"], "reason": ["type": "string"],
                               "avoid": ["type": "array", "items": ["type": "string"]]]]
    }
}

// Validate calls alongside their advertised input schema.
extension MCPServer {
    enum ToolCallValidation {
        case valid(ToolName, provider: String?, summary: Bool, workers: Int?)
        case invalid(String)
    }

    func validateToolCall(params: Any?) -> ToolCallValidation {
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
        let allowed: Set<String> = tool == .usage ? ["provider", "detail"] : tool == .route ? ["for", "workers"] : []
        guard Set(arguments.keys).isSubset(of: allowed) else {
            return .invalid("Unknown tool argument.")
        }
        return validateArguments(arguments, for: tool)
    }

    private func validateArguments(_ arguments: [String: Any], for tool: ToolName) -> ToolCallValidation {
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
        var workers: Int?
        if let value = arguments["workers"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let count = value as? Int, Self.workerRange.contains(count) else {
                return .invalid("workers must be an integer from 1 to \(Self.workerRange.upperBound).")
            }
            workers = count
        }
        return .valid(tool, provider: provider, summary: arguments["detail"] != nil, workers: workers)
    }

    static func boundedDiagnosticName(_ name: String) -> String {
        var bytes = Array(name.utf8.prefix(128))
        while !bytes.isEmpty {
            if let bounded = String(bytes: bytes, encoding: .utf8) {
                return bounded
            }
            bytes.removeLast()
        }
        return ""
    }
}

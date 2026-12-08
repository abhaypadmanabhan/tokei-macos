import CryptoKit
import Foundation

enum LimitsCommand {
    static func run(arguments: [String], reader: SnapshotReader = SnapshotReader()) -> Int32 {
        guard arguments == ["--json"] else {
            FileHandle.standardError.write(Data("Usage: tokei limits --json\n".utf8))
            return 64
        }

        let now = reader.now()
        guard let snapshot = try? reader.read(),
              snapshot.schemaVersion == AgentSnapshot.currentSchemaVersion,
              snapshot.stale != true, snapshot.generatedAt <= now.addingTimeInterval(60) else {
            FileHandle.standardError.write(Data("tokei limits: snapshot missing, invalid or stale.\n".utf8))
            return 69
        }

        let export = LimitsExport(snapshot: snapshot, now: now)
        guard let data = try? AgentSnapshot.makeEncoder().encode(export) else { return 69 }
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
        return export.accounts.contains { $0.windows.contains { !$0.stale } } ? 0 : 69
    }
}

private struct LimitsExport: Encodable {
    let version = 1
    let generatedAt: Date
    let accounts: [Account]

    init(snapshot: AgentSnapshot, now: Date) {
        generatedAt = snapshot.generatedAt
        let providers = Dictionary(snapshot.providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        accounts = SnapshotReader.providerIDs.sorted().flatMap { id -> [Account] in
            let provider = providers[id]
            if let accounts = provider?.accounts, !accounts.isEmpty {
                return accounts.map {
                    Account(provider: id, identity: Self.accountIdentity($0, provider: id),
                            readings: $0.windows, now: now)
                }
            }
            return [Account(provider: id, identity: nil, planLabel: provider?.planLabel,
                            readings: provider?.windows ?? [], now: now)]
        }
    }

    private static func accountIdentity(_ account: AgentAccount, provider: String) -> String {
        if let id = account.accountID,
           id.range(of: "^" + provider + ":(local:)?[a-f0-9]{64}$", options: .regularExpression) != nil {
            return id
        }
        return provider + ":" + digest(account.accountID ?? account.id)
    }

    struct Account: Encodable {
        let provider: String
        let id: String
        let planLabel: String?
        let status: String
        let reason: String?
        let reasonCode: String?
        let windows: [Window]

        init(provider: String, identity: String?, planLabel: String? = nil, readings: [AgentWindow], now: Date) {
            self.provider = provider
            self.planLabel = AgentSnapshot.publicQuotaText(planLabel)
            id = identity ?? provider + ":default"
            windows = provider == "gemini" ? [] : readings.compactMap {
                Window(reading: $0, provider: provider, now: now)
            }
            if windows.contains(where: { !$0.stale }) {
                status = "available"
                reason = nil
                reasonCode = nil
            } else {
                status = provider == "gemini" ? "unsupported" : "unavailable"
                if provider == "gemini" {
                    reasonCode = "unsupported"
                    reason = "Gemini subscription limits are unsupported in Tokei."
                } else if !windows.isEmpty {
                    reasonCode = "stale"
                    reason = "All quota readings are stale or expired."
                } else if readings.isEmpty {
                    reasonCode = "no_reading"
                    reason = provider == "antigravity"
                        ? "Antigravity local model limits are unavailable. Open Antigravity and enable Live quota."
                        : "No quota reading is available."
                } else {
                    reasonCode = "untrusted"
                    reason = "Quota readings are unconfirmed."
                }
            }
        }
    }

    struct Window: Encodable {
        let id: String
        let kind: String
        let label: String
        let usedPercent: Double
        let remainingPercent: Double
        let resetsAt: Date?
        let observedAt: Date?
        let stale: Bool
        let confidence: String
        let source: String

        init?(reading: AgentWindow, provider: String, now: Date) {
            guard (0...100).contains(reading.usedPercent),
                  ["official", "local_estimate"].contains(reading.confidence) else { return nil }
            let monthlySpend = provider == "claude_code" && reading.bucketKey == "claude_extra_usage"
            if monthlySpend, !reading.source.contains(" USD enabled") { return nil }
            kind = Self.kind(for: reading.type, provider: provider, monthlySpend: monthlySpend)
            let identity = reading.bucketKey ?? reading.label ?? reading.type
            id = kind + ":" + LimitsExport.digest(identity)
            label = monthlySpend ? "Monthly spend" : AgentSnapshot.publicQuotaText(reading.label) ?? kind.capitalized
            usedPercent = reading.usedPercent
            remainingPercent = 100 - reading.usedPercent
            resetsAt = reading.resetsAt
            observedAt = reading.observedAt
            let age = observedAt.map { now.timeIntervalSince($0) }
            let isRecent = age.map { (-60...1_800).contains($0) } ?? false
            stale = !isRecent || (resetsAt.map { $0 <= now } ?? false)
            confidence = reading.confidence
            source = AgentSnapshot.publicQuotaText(reading.source) ?? "Tokei"
        }

        private static func kind(for type: String, provider: String, monthlySpend: Bool) -> String {
            if monthlySpend { return "monthly" }
            switch type {
            case "session", "fiveHour": return "session"
            case "weekly": return "weekly"
            case "perModel" where provider == "claude_code": return "weekly"
            case "monthly": return "monthly"
            default: return "other"
            }
        }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

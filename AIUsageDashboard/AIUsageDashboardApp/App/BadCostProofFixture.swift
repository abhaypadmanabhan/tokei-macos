#if DEBUG
import Foundation
import AIUsageDashboardCore

extension DemoFixture {
    /// Files are removed after each real provider read; no real logs or credentials are used.
    static func badCostSnapshot(for id: ProviderID) async throws -> ProviderSnapshot {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-bad-cost-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
        if id == .cline {
            let session = root.appendingPathComponent("data/sessions/proof", isDirectory: true)
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            let messages = [0.50, -3.00, 1.25].enumerated().map { index, cost in
                """
                {"id":"cost-\(index)","ts":\(timestamp),"metrics":{"inputTokens":10,"cost":\(cost)}}
                """
            }.joined(separator: ",")
            try "{\"messages\":[\(messages)]}".write(
                to: session.appendingPathComponent("proof.messages.json"), atomically: true, encoding: .utf8
            )
            return try await ClineProvider(clineDirectory: root).fetchSnapshot()
        }
        let messages = root.appendingPathComponent("storage/message/proof", isDirectory: true)
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        for (index, cost) in ["0.50", "\"NaN\"", "\"inf\"", "-1", "1.25"].enumerated() {
            let message = """
            {"role":"assistant","time":{"created":\(timestamp)},"tokens":{"input":10},"cost":\(cost)}
            """
            try message.write(to: messages.appendingPathComponent("cost-\(index).json"),
                              atomically: true, encoding: .utf8)
        }
        // Keep Go disabled without writing preferences or replacing launch arguments.
        let defaults = BadCostProofDefaults()
        return try await OpencodeProvider(opencodeDirectory: root, userDefaults: defaults).fetchSnapshot()
    }

}
/// The proof provider only reads the Go opt-in flag; never persist a fixture preference.
private final class BadCostProofDefaults: UserDefaults, @unchecked Sendable {
    override func object(forKey defaultName: String) -> Any? {
        defaultName == "opencodeGoLiveQuotaEnabled" ? false : super.object(forKey: defaultName)
    }

    override func bool(forKey defaultName: String) -> Bool {
        defaultName == "opencodeGoLiveQuotaEnabled" ? false : super.bool(forKey: defaultName)
    }
}
#endif

import Foundation

/// `tokei status [--json]` — print the snapshot as a table or raw JSON.
enum StatusCommand {
    static func run(json: Bool, reader: SnapshotReader = SnapshotReader()) -> Int32 {
        do {
            let now = reader.now()
            var snapshot: AgentSnapshot
            var advice: String?
            do {
                snapshot = try reader.read()
                if snapshot.stale == true {
                    advice = SnapshotReader.staleAdvice(generatedAt: snapshot.generatedAt, now: now,
                                                        appIsRunning: reader.appIsRunning)
                }
            } catch let error as SnapshotReadError {
                FileHandle.standardError.write(Data((error.message + "\n").utf8))
                snapshot = AgentSnapshot(generatedAt: now, providers: [], aggregateUtilizationPercent: nil,
                                         recommendation: nil, stale: true)
                advice = reader.missingSnapshotAdvice()
            }
            if snapshot.paidCapacityUsed == nil {
                snapshot.paidCapacityUsed = AgentPaidCapacityUsed(
                    since: snapshot.generatedAt.addingTimeInterval(-7 * 86_400), through: snapshot.generatedAt,
                    usedPercent: nil, windows: [], excluded: [])
            }
            if json {
                if let advice { FileHandle.standardError.write(Data((advice + "\n").utf8)) }
                let encoder = AgentSnapshot.makeEncoder()
                encoder.outputFormatting.insert(.prettyPrinted)
                let data = try encoder.encode(snapshot)
                guard let text = String(bytes: data, encoding: .utf8) else {
                    FileHandle.standardError.write(Data("tokei: failed to encode snapshot as UTF-8\n".utf8))
                    return 1
                }
                print(text)
            } else {
                print(StatusFormatting.table(for: snapshot, advice: advice))
            }
            // A stale read still succeeds — it's flagged in the output, not an error.
            return snapshot.paidCapacityUsed?.usedPercent == nil ? 69 : 0
        } catch {
            FileHandle.standardError.write(Data("tokei: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}

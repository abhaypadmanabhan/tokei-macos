import SwiftUI
import AIUsageDashboardCore

extension OverviewView {
    @ViewBuilder
    var capacitySection: some View {
        if let capacity = viewModel.overviewCapacity, !capacity.rows.isEmpty {
            VStack(alignment: .leading, spacing: PadzySpace.s) {
                HairlineDivider()
                SectionHeading("Paid capacity · Last 7 days")
                ForEach(capacity.rows) { row in
                    capacityRow(row)
                }
                Text(capacity.total)
                    .font(.sans(size: 15, weight: .medium))
                    .foregroundColor(PadzyTheme.ink)
                if let comparison = capacity.comparison {
                    Text(comparison)
                        .font(.sans(size: 15))
                        .foregroundColor(PadzyTheme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Based on stored readings; unobserved resets are not estimated.")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink4)
            }
            .task(id: viewModel.showingSettings) {
                #if DEBUG
                if UserDefaults.standard.string(forKey: "TokeiProofFixture") == "demo" {
                    claudeCapacityUsageEnabled = false
                    return
                }
                #endif
                switch ClaudeStatusLine().status() {
                case .off: claudeCapacityUsageEnabled = false
                case .waiting, .received, .reconnect: claudeCapacityUsageEnabled = true
                case .unavailable: claudeCapacityUsageEnabled = nil
                }
            }
        }
    }

    @ViewBuilder
    private func capacityRow(_ row: OverviewCapacity.Row) -> some View {
        let enabled = row.providerID == .claudeCode
            ? claudeCapacityUsageEnabled : row.providerID.flatMap { ProviderMetadata.liveUsageEnabled(for: $0) }
        if let label = row.recoveryLabel(usageEnabled: enabled), let provider = row.providerID {
            Button { viewModel.openSetup(for: provider) } label: {
                HStack(spacing: PadzySpace.s) {
                    Text(row.text).foregroundColor(PadzyTheme.ink3)
                    Spacer(minLength: 8)
                    Text(label).foregroundColor(PadzyTheme.accent)
                }
                .font(.sans(size: 15))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) for \(row.providerName)")
            .accessibilityHint("Opens this provider’s usage row in Settings")
        } else {
            Text(row.waitingText ?? row.text)
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

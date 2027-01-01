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
                if !capacity.weeks.isEmpty {
                    Text("Paid capacity · Last 4 weeks")
                        .font(.sans(size: 15, weight: .medium))
                        .foregroundColor(PadzyTheme.ink)
                        .padding(.top, PadzySpace.s)
                    ForEach(capacity.weeks) { week in
                        capacityWeek(week)
                    }
                }
                if let notice = capacity.lowUseNotice {
                    lowUseNotice(notice)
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

    private func lowUseNotice(_ notice: OverviewCapacity.LowUseNotice) -> some View {
        HStack(alignment: .top, spacing: PadzySpace.s) {
            Text(notice.sentence)
                .font(.sans(size: 15, weight: .medium))
                .foregroundColor(PadzyTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let url = notice.managePlanURL {
                Button("Manage plan") { NSWorkspace.shared.open(url) }
                    .fixedSize()
                    .accessibilityLabel(notice.managePlanAccessibilityLabel)
                    .accessibilityHint("Opens the provider’s plan page in your default browser")
            }
        }
    }

    private func capacityWeek(_ week: OverviewCapacity.Week) -> some View {
        HStack(spacing: PadzySpace.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(week.label)
                    .font(.sans(size: 15))
                if let coverage = week.coverage {
                    Text(coverage)
                        .font(.sans(size: 13))
                }
            }
            .frame(width: 140, alignment: .leading)
            if let percent = week.usedPercent {
                ProgressView(value: percent, total: 100)
                    .progressViewStyle(.linear)
                    .tint(PadzyTheme.ink3)
                    .accessibilityHidden(true)
            } else {
                Spacer(minLength: 0)
            }
            Text(week.value)
                .font(.sans(size: 15))
                .monospacedDigit()
                .frame(width: 90, alignment: .trailing)
        }
        .foregroundColor(PadzyTheme.ink3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(week.label), \(week.value)" + (week.coverage.map { ", " + $0 } ?? ""))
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

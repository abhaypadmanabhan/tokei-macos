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
                    Text(row.text)
                        .font(.sans(size: 15))
                        .foregroundColor(PadzyTheme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(capacity.total)
                    .font(.sans(size: 15, weight: .medium))
                    .foregroundColor(PadzyTheme.ink)
                Text("Based on stored readings; unobserved resets are not estimated.")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink4)
            }
        }
    }
}

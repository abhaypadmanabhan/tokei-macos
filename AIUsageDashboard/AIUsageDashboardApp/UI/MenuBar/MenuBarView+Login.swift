import SwiftUI
import AIUsageDashboardCore

extension MenuBarView {
    @ViewBuilder var briefingLoginLine: some View {
        let offer = loginItem.showsPopoverOffer(
            snapshots: activeSnapshots, briefingEnabled: briefingEnabled, alertsEnabled: notificationsEnabled,
            notificationsDenied: notificationAuthorization.isDenied,
            wasteLinePresent: viewModel.unusedPaidPlansSentence != nil
        )
        // After an answer, keep only the action's recovery visible.
        // The persisted answer prevents another offer, even if Settings later turns login off.
        let recovery = loginItem.failure != nil || (loginItem.popoverAnswered && loginItem.status == .requiresApproval)
        if viewModel.unusedPaidPlansSentence == nil && (offer || recovery) {
            VStack(alignment: .leading, spacing: PadzySpace.xs) {
                if offer {
                    Text("The morning briefing needs Tokei running.")
                        .font(.sans(size: 11))
                        .foregroundColor(PadzyTheme.ink3)
                    HStack(spacing: PadzySpace.m) {
                        Button("Open at login") { loginItem.answerPopoverOffer(enable: true) }
                        Button("Not now") { loginItem.answerPopoverOffer(enable: false) }
                    }
                    .buttonStyle(.plain)
                    .font(.sans(size: 11, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink)
                }
                if loginItem.status == .requiresApproval {
                    LoginItemApprovalRow(loginItem: loginItem)
                }
                LoginItemFailureRow(loginItem: loginItem)
                if loginItem.failure != nil {
                    Button("Open at login") { loginItem.setEnabled(true) }
                        .font(.sans(size: 11, weight: .semibold))
                        .foregroundColor(PadzyTheme.ink)
                        .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            HairlineDivider()
        }
    }
}

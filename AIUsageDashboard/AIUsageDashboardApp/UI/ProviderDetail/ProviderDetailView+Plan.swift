import SwiftUI
import AIUsageDashboardCore

// The plan-only half of the drill-in: plan cost, credits, and the value comparison a
// metered provider shows in place of quota windows. Its own file for the same reason the
// Accounts and Metrics sections have theirs — `ProviderDetailView.swift` is the surface.

extension ProviderDetailView {
    var copilotBillingSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeading("GitHub billing this month")
            FlowLayout(hSpacing: 40, vSpacing: 20) {
                ForEach(copilotBillingWindows) { window in
                    if let count = window.used, let label = window.label {
                        planStatBlock(caption: label, value: count.formatted(), numeric: count)
                    }
                }
                if let cost = snapshot.costUsage, cost.confidence == .providerReported,
                   let amount = cost.amount, let currency = cost.currency {
                    planStatBlock(
                        caption: "Billed",
                        value: amount.formatted(.currency(code: currency)),
                        numeric: amount
                    )
                }
            }
        }
    }

    // MARK: - 5 · Plan & credits (plan-only)

    var planCreditsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeading("Plan & credits")

            if let credits = creditsWindow, let display = creditsDisplay(credits) {
                HStack(spacing: 16) {
                    Text(display.barLabel)
                        .font(.sans(size: 13))
                        .foregroundColor(PadzyTheme.ink2)
                        .frame(minWidth: 100, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(PadzyTheme.hairline)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(PadzyTheme.quotaColor(display.fraction * 100))
                                .frame(width: geo.size.width * CGFloat(display.fraction))
                                .animation(
                                    LiveNumberMotion.animation(reduceMotion: reduceMotion),
                                    value: display.fraction
                                )
                        }
                    }
                    .frame(height: 6)
                    .frame(minWidth: 140, maxWidth: .infinity)
                    Text(display.readout)
                        .font(.mono(size: 13.5))
                        .monospacedDigit()
                        .foregroundColor(PadzyTheme.ink)
                        .rollingNumber(credits.used ?? display.fraction * 100, reduceMotion: reduceMotion)
                }

                FlowLayout(hSpacing: 40, vSpacing: 20) {
                    ForEach(display.stats, id: \.caption) { stat in
                        planStatBlock(caption: stat.caption, value: stat.value, numeric: stat.numeric)
                    }
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\u{2014}")
                    .font(.mono(size: 13))
                    .foregroundColor(PadzyTheme.ink4)
                Text("Tokei doesn’t measure local token usage for \(snapshot.displayName).")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .frame(maxWidth: 560, alignment: .leading)
            .overlay(
                RoundedRectangle(cornerRadius: PadzyRadius.cell, style: .continuous)
                    .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundColor(PadzyTheme.border2)
            )

            OnlineOfferLine(providerID: snapshot.providerID, quota: quota, action: onEnableOnline)
        }
    }

    private func planStatBlock(caption: String, value: String, numeric: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.mono(size: 22, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingNumber(numeric, reduceMotion: reduceMotion)
            Text(caption)
                .font(.sans(size: 13, weight: .medium))
                .foregroundColor(PadzyTheme.ink3)
        }
        .fixedSize()
    }

    private struct CreditsDisplay {
        let barLabel: String
        let readout: String
        let fraction: Double
        let stats: [(caption: String, value: String, numeric: Double?)]
    }

    /// Preserves the capabilityPane "used" vs "left" nuance: a window reporting
    /// `used` reads as "Credits used"; a balance-style window (only `remaining`)
    /// reads as "Credits left".
    private func creditsDisplay(_ window: QuotaWindow) -> CreditsDisplay? {
        func fmt(_ value: Double) -> String { TokenFormatter.format(Int(value.rounded())) }

        if let used = window.used {
            if let limit = window.limit, limit > 0 {
                return CreditsDisplay(
                    barLabel: "Credits used",
                    readout: "\(fmt(used)) / \(fmt(limit))",
                    fraction: min(1, max(0, used / limit)),
                    stats: [("Credits left", fmt(max(0, limit - used)), max(0, limit - used)),
                            ("Credits total", fmt(limit), limit)]
                )
            }
            return CreditsDisplay(
                barLabel: "Credits used",
                readout: fmt(used),
                fraction: min(1, max(0, used / 100)),
                stats: [("Credits used", fmt(used), used)]
            )
        }

        if let remaining = window.remaining {
            if let limit = window.limit, limit > 0 {
                let used = max(0, limit - remaining)
                return CreditsDisplay(
                    barLabel: "Credits used",
                    readout: "\(fmt(used)) / \(fmt(limit))",
                    fraction: min(1, max(0, used / limit)),
                    stats: [("Credits left", fmt(remaining), remaining),
                            ("Credits total", fmt(limit), limit)]
                )
            }
            return CreditsDisplay(
                barLabel: "Credits left",
                readout: fmt(remaining),
                fraction: 0,
                stats: [("Credits left", fmt(remaining), remaining)]
            )
        }

        return nil
    }
}

/// The plan section's line in place of a reading: the Enable action while the provider's
/// live usage is off, a plain note while it is already on (its own warning above says why
/// nothing has landed).
struct OnlineOfferLine: View {
    let providerID: ProviderID
    let quota: ProviderDetailQuota
    let action: () -> Void
    /// Read by body so Settings changes invalidate this line without a dashboard refresh.
    @AppStorage private var liveSwitch: Bool

    init(providerID: ProviderID, quota: ProviderDetailQuota, action: @escaping () -> Void) {
        self.providerID = providerID
        self.quota = quota
        self.action = action
        let key = ProviderMetadata.liveQuotaEnabledKey(for: providerID)
        _liveSwitch = AppStorage(
            wrappedValue: key.flatMap { ProviderMetadata.liveUsageDefaults[$0] } ?? false,
            key ?? "detail.noLive.\(providerID.rawValue)"
        )
    }

    var body: some View {
        switch quota.onlineOffer(
            liveOn: ProviderMetadata.liveQuotaEnabledKey(for: providerID) == nil ? nil : liveSwitch
        ) {
        case .enable:
            Button(action: action) {
                // Secondary, not the view's one accent: an ink outline at the theme's 3:1
                // non-text floor in both modes (border2 is a hairline, too faint on dark).
                Text(label)
                    .font(.mono(size: 12.5, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .overlay(
                        RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                            .stroke(PadzyTheme.ink4, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous))
            }
            .buttonStyle(.plain)
        case .waiting:
            Text("Online sync is on. No reading yet.")
                .font(.sans(size: 13))
                .foregroundColor(PadzyTheme.ink3)
        case nil:
            EmptyView()
        }
    }

    private var label: String {
        providerID == .cursor ? "Enable online in Settings" : "Enable online sync \u{2192}"
    }
}

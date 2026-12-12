import SwiftUI
import AIUsageDashboardCore

/// One resolved agent cell for the Overview grid: identity + the stat the mockup
/// shows for the active lens (Usage → today tokens; Quota → used% + a `% left`
/// substat / an honest connect state), its ink level, whether the number is an
/// estimate (dotted underline), and whether this agent carries the single "most
/// headroom" dot.
struct AgentCellModel: Identifiable {
    let providerID: ProviderID
    let name: String
    let stat: String
    var statValue: Double? = nil
    let statColor: Color
    /// Secondary line under the stat: "5.21M today" in Usage, "no price data" in Cost.
    var substat: String? = nil
    var substatColor: Color = PadzyTheme.ink5
    /// A caption of words ("no price data") reads in the body font; mono is for numbers.
    var substatIsWords = false
    var cacheReadsCaption: String?
    /// Estimated today tokens → subtle dotted underline + a `.help` tooltip.
    let isEstimated: Bool
    /// Where a below-high figure came from ("Estimated from local logs"); `nil` when high.
    var confidenceCaption: String?
    /// The single emptiest quota-bearing agent → a green "route here" dot.
    let hasHeadroom: Bool

    var id: ProviderID { providerID }
}

/// The mockup's 1px-gap agent grid: window-coloured cells over a hairline backing,
/// so the 1px gaps and the outer rounded border read as crisp hairlines. Column
/// count comes from measured width (reflow: 4 → 3 → 2 → 1). A partial last row is
/// padded with window-coloured fillers so the backing never shows as a dark block.
struct AgentGrid: View {
    let models: [AgentCellModel]
    let onSelect: (ProviderID) -> Void

    @State private var width: CGFloat = 0

    private var columns: Int {
        switch width {
        case 720...: return 4
        case 520..<720: return 3
        case 340..<520: return 2
        default: return max(1, min(2, models.count))
        }
    }

    var body: some View {
        let cols = columns
        let rows = stride(from: 0, to: models.count, by: cols).map { start in
            Array(models[start..<min(start + cols, models.count)])
        }

        VStack(spacing: 1) {
            ForEach(rows.indices, id: \.self) { rowIndex in
                HStack(spacing: 1) {
                    ForEach(0..<cols, id: \.self) { columnIndex in
                        if columnIndex < rows[rowIndex].count {
                            AgentGridCell(model: rows[rowIndex][columnIndex], onSelect: onSelect)
                        } else {
                            // Filler keeps the last row window-coloured, not hairline.
                            Rectangle().fill(PadzyTheme.window)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(PadzyTheme.hairline)
        .clipShape(RoundedRectangle(cornerRadius: PadzyRadius.cell, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.cell, style: .continuous)
                .stroke(PadzyTheme.hairline, lineWidth: 1)
        )
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: OverviewWidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(OverviewWidthKey.self) { width = $0 }
    }
}

/// A single agent cell — a button into the provider drill-in. Tinted mark + name,
/// then the stat, with the optional headroom dot top-right and the optional dotted
/// confidence underline on the number.
struct AgentGridCell: View {
    let model: AgentCellModel
    let onSelect: (ProviderID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            onSelect(model.providerID)
        } label: {
            VStack(alignment: .leading, spacing: PadzySpace.m) {
                HStack(alignment: .top, spacing: PadzySpace.s) {
                    ProviderIcon(provider: model.providerID, size: 16)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(model.name)
                        .font(.sans(size: 12, weight: .medium))
                        .foregroundColor(PadzyTheme.ink2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    if model.hasHeadroom {
                        Text("Send here next")
                            .font(.sans(size: 12))
                            .foregroundColor(PadzyTheme.ink3)
                            .accessibilityLabel("Send work here next")
                    }
                }
                stat
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .background(PadzyTheme.window)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel([model.name, model.stat, model.confidenceCaption,
                              model.substat, model.cacheReadsCaption].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens \(model.name) detail")
    }

    @ViewBuilder
    private var stat: some View {
        VStack(alignment: .leading, spacing: 3) {
            if model.isEstimated {
                Text(model.stat)
                    .font(.mono(size: 18, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(model.statColor)
                    .rollingNumber(model.statValue, reduceMotion: reduceMotion)
                DottedUnderline()
                    .fixedSize()
                    .help(model.confidenceCaption ?? "Estimated, not reported by the provider")
            } else {
                Text(model.stat)
                    .font(.mono(size: 18, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(model.statColor)
                    .rollingNumber(model.statValue, reduceMotion: reduceMotion)
            }

            if let substat = model.substat {
                Text(substat)
                    .font(model.substatIsWords ? .sans(size: 12) : .mono(size: 12))
                    .monospacedDigit()
                    .foregroundColor(model.substatColor)
                    .lineLimit(1)
            }
            if let caption = model.confidenceCaption {
                Text(caption)
                    .font(.sans(size: 12))
                    .foregroundColor(PadzyTheme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let caption = model.cacheReadsCaption {
                Text(caption)
                    .font(.sans(size: 12))
                    .foregroundColor(model.substatColor)
            }
        }
    }
}

/// Agents named once on one quiet line instead of as empty tiles or bars: those with no
/// tokens in the selected range (Usage), or with no live quota source (Quota). Each name is
/// still a way into that agent's drill-in.
struct QuietAgentsLine: View {
    var lead = "No usage in this range:"
    let providers: [(id: ProviderID, name: String)]
    let onSelect: (ProviderID) -> Void

    var body: some View {
        FlowLayout(hSpacing: 6, vSpacing: 6) {
            Text(lead)
                .font(.sans(size: 15))
                .foregroundColor(PadzyTheme.ink4)
            ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                Button {
                    onSelect(provider.id)
                } label: {
                    Text(provider.name + (index < providers.count - 1 ? "," : ""))
                        .font(.sans(size: 15))
                        .foregroundColor(PadzyTheme.ink3)
                        .underline(true, color: PadzyTheme.ink5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(provider.name)")
                .accessibilityLabel("\(provider.name)")
                .accessibilityHint("Opens \(provider.name) detail")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

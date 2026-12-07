import SwiftUI
import Charts
import AIUsageDashboardCore

/// Daily token totals, with each provider's contribution preserved in the stack and callout.
struct ProviderUsageChart: View {
    let days: [ProviderUsageDay]
    let providerName: (ProviderID) -> String

    @State private var hoveredDay: Date?
    @State private var selectedDay: Date?

    private var providers: [ProviderID] {
        let active = Set(days.flatMap { $0.providers.map(\.provider) })
        return ProviderID.allCases.filter { active.contains($0) }
    }

    private var detail: ProviderUsageDay? {
        let date = hoveredDay ?? selectedDay
        return days.first { $0.date == date }
    }

    var body: some View {
        if days.isEmpty {
            Text("No usage recorded")
                .font(.sans(size: 13))
                .foregroundStyle(PadzyTheme.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PadzyTheme.ground.opacity(0.4))
        } else {
            VStack(alignment: .leading, spacing: PadzySpace.m) {
                chart
                legend
            }
        }
    }

    private var chart: some View {
        Chart {
            ForEach(days) { day in
                ForEach(day.providers) { contribution in
                    BarMark(
                        x: .value("Day", day.date, unit: .day),
                        y: .value("Tokens", contribution.tokens),
                        width: .ratio(0.65),
                        stacking: .standard
                    )
                    .foregroundStyle(by: .value("Provider", contribution.provider.rawValue))
                    .accessibilityLabel("\(ChartDayLabel.callout(day.date)), \(providerName(contribution.provider))")
                    .accessibilityValue(
                        "\(contribution.tokens.formatted()) tokens; day total \(day.tokens.formatted()) tokens"
                    )
                }
            }

            if let detail {
                RuleMark(x: .value("Day", detail.date, unit: .day))
                    .foregroundStyle(PadzyTheme.ink3)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartForegroundStyleScale(domain: providers.map(\.rawValue), range: providers.map { AgentTint.color($0) })
        .chartLegend(.hidden)
        .chartYScale(domain: .automatic(includesZero: true))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(ChartDayLabel.relative(date))
                            .font(.sans(size: 11))
                            .foregroundStyle(PadzyTheme.ink3)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(PadzyTheme.hairline)
                AxisValueLabel {
                    if let tokens = value.as(Int.self) {
                        Text(TokenFormatter.format(tokens))
                            .font(.sans(size: 13))
                            .monospacedDigit()
                            .foregroundStyle(PadzyTheme.ink3)
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            hoveredDay = day(at: location, proxy: proxy, geometry: geometry)?.date
                        case .ended:
                            hoveredDay = nil
                        }
                    }
                    .onTapGesture { location in
                        let date = day(at: location, proxy: proxy, geometry: geometry)?.date
                        selectedDay = selectedDay == date ? nil : date
                    }
            }
        }
        // A Charts annotation on the full-height rule can be clipped out of the plot.
        // Keep the readout in the chart's own bounds, above its marks and pointer layer.
        .overlay(alignment: detail?.prefersLeadingCallout(in: days) == true ? .topLeading : .topTrailing) {
            if let detail {
                callout(detail)
                    .padding(PadzySpace.s)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityRepresentation {
            VStack {
                ForEach(days) { day in
                    Button(ChartDayLabel.callout(day.date)) { selectedDay = day.date }
                        .accessibilityValue(accessibilitySummary(day))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Daily usage by provider")
        }
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)],
                  alignment: .leading, spacing: PadzySpace.s) {
            ForEach(providers, id: \.self) { id in
                HStack(spacing: PadzySpace.xs) {
                    Rectangle().fill(AgentTint.color(id)).frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(providerName(id))
                        .font(.sans(size: 12))
                        .foregroundStyle(PadzyTheme.ink2)
                }
            }
        }
    }

    private func day(at location: CGPoint, proxy: ChartProxy, geometry: GeometryProxy) -> ProviderUsageDay? {
        let plot = geometry[proxy.plotAreaFrame]
        guard plot.contains(location),
              let date: Date = proxy.value(atX: location.x - plot.minX) else { return nil }
        return days.first { Calendar.current.isDate($0.date, inSameDayAs: date) }
    }

    private func accessibilitySummary(_ day: ProviderUsageDay) -> String {
        let values = day.providers.map { "\(providerName($0.provider)), \($0.tokens.formatted()) tokens" }
        return (values + ["Total, \(day.tokens.formatted()) tokens"]).joined(separator: "; ")
    }

    private func callout(_ day: ProviderUsageDay) -> some View {
        VStack(alignment: .leading, spacing: PadzySpace.xs) {
            Text(ChartDayLabel.callout(day.date))
                .font(.sans(size: 12, weight: .semibold))
                .foregroundStyle(PadzyTheme.ink2)
            ForEach(day.providers) { contribution in
                HStack(spacing: PadzySpace.s) {
                    Rectangle().fill(AgentTint.color(contribution.provider)).frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    Text(providerName(contribution.provider))
                    Spacer(minLength: PadzySpace.l)
                    Text(TokenFormatter.format(contribution.tokens)).monospacedDigit()
                }
                .foregroundStyle(PadzyTheme.ink2)
            }
            Divider()
            HStack {
                Text("Total")
                Spacer(minLength: PadzySpace.l)
                Text(TokenFormatter.format(day.tokens)).monospacedDigit()
            }
            .fontWeight(.semibold)
            .foregroundStyle(PadzyTheme.ink)
        }
        .font(.sans(size: 13))
        .padding(PadzySpace.s)
        .background(PadzyTheme.panel, in: RoundedRectangle(cornerRadius: PadzyRadius.control))
        .overlay(RoundedRectangle(cornerRadius: PadzyRadius.control).stroke(PadzyTheme.border2))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

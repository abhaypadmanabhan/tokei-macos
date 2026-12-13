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

    /// Explicit endpoints ensure the last bar is labelled Today at every range.
    private var axisDates: [Date] {
        guard let first = days.first?.date, let last = days.last?.date else { return [] }
        let indices = [0, (days.count - 1) / 3, (days.count - 1) * 2 / 3, days.count - 1]
        return Array(Set([first, last] + indices.map { days[$0].date })).sorted()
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
                RuleMark(
                    x: .value("Day", detail.date, unit: .day),
                    yStart: .value("Tokens", 0),
                    yEnd: .value("Tokens", days.map(\.tokens).max() ?? 0)
                )
                    .foregroundStyle(PadzyTheme.ink3)
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartForegroundStyleScale(domain: providers.map(\.rawValue), range: providers.map { Self.seriesColor($0) })
        .chartLegend(.hidden)
        .chartYScale(domain: .automatic(includesZero: true), range: .plotDimension(
            endPadding: ProviderCalloutLayout.reservedHeight(providerCount: providers.count)
        ))
        .chartXAxis {
            AxisMarks(values: axisDates) { value in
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
                let plot = geometry[proxy.plotAreaFrame]
                ZStack(alignment: .topLeading) {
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
                    if let detail {
                        let frame = ProviderCalloutLayout.frame(in: plot, providerCount: providers.count)
                        callout(detail)
                            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                            .offset(x: frame.minX, y: frame.minY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        // Readout and bars share the plot's coordinate space. A permanent top
        // shelf keeps every bar visible and prevents selection from moving the chart.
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

    /// This chart's data hue must never flow back into legacy template provider marks.
    static func seriesColor(_ id: ProviderID) -> Color {
        id == .cursor ? PadzyTheme.cursorSeries : AgentTint.color(id)
    }

    private var legend: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .leading)],
                  alignment: .leading, spacing: PadzySpace.s) {
            ForEach(providers, id: \.self) { id in
                HStack(spacing: PadzySpace.xs) {
                    Rectangle().fill(Self.seriesColor(id)).frame(width: 10, height: 10)
                        .accessibilityHidden(true)
                    Text(providerName(id))
                        .lineLimit(1)
                    if let detail {
                        Text(TokenFormatter.format(detail.providers.first { $0.provider == id }?.tokens ?? 0))
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .font(.sans(size: 12))
                .foregroundStyle(PadzyTheme.ink2)
                .frame(height: 16)
                .accessibilityElement(children: .combine)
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
        Text("\(ChartDayLabel.callout(day.date)) · Total \(TokenFormatter.format(day.tokens))")
            .font(.sans(size: 12, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(PadzyTheme.ink)
            .lineLimit(1)
            .padding(.horizontal, PadzySpace.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(PadzyTheme.panel, in: RoundedRectangle(cornerRadius: PadzyRadius.control))
            .accessibilityElement(children: .combine)
    }
}

/// Geometry shared by the plot's reserved readout shelf and its overlay. No mark
/// can reach the shelf: endPadding removes it from the quantitative Y range.
enum ProviderCalloutLayout {
    static func reservedHeight(providerCount _: Int) -> CGFloat {
        // Kept independent of provider count: values belong in the existing legend.
        28
    }

    static func frame(in plot: CGRect, providerCount: Int) -> CGRect {
        CGRect(
            x: plot.minX + 4, y: plot.minY,
            width: max(0, min(plot.width - 8, 360)),
            height: max(0, min(plot.height, reservedHeight(providerCount: providerCount)))
        )
    }
}

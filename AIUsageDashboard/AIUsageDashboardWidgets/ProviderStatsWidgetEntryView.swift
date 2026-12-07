import SwiftUI
import WidgetKit

struct ProviderStatsWidgetEntryView: View {
    let entry: ProviderEntry
    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.colorScheme) private var colorScheme
    private let renderFamily: WidgetFamily?

    /// WidgetKit supplies the family in production; off-host renders use the identical view body.
    init(entry: ProviderEntry, family: WidgetFamily? = nil) {
        self.entry = entry
        self.renderFamily = family
    }

    private var family: WidgetFamily { renderFamily ?? environmentFamily }
    private var dark: Bool { colorScheme == .dark }
    private var ink: Color { dark ? PadzyTheme.ink : Color(hex: "202027") }
    private var secondaryInk: Color { dark ? PadzyTheme.ink3 : Color(hex: "54545C") }
    private var stale: Bool { entry.snapshot.isStale(at: entry.date, lowPower: entry.lowPower) }

    static func containerColor(for scheme: ColorScheme) -> Color {
        scheme == .dark ? PadzyTheme.menuPanel : Color(hex: "F3F3F6")
    }

    var body: some View {
        Group {
            if let usage = entry.snapshot.usage {
                HStack(alignment: .center, spacing: PadzySpace.l) {
                    figures(usage)
                    if family == .systemMedium {
                        WidgetWeeklyUsage(tokens: usage.sevenDayTokens, topModel: usage.topModel, ink: secondaryInk)
                    }
                }
            } else if entry.snapshot.issue != nil {
                issueMessage
            } else {
                Text("Open Tokei to start tracking")
                    .font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(ink)
        .containerBackground(for: .widget) { Self.containerColor(for: colorScheme) }
        .widgetURL(URL(string: "\(WidgetSnapshot.urlScheme)://\(destination)"))
    }

    private func figures(_ usage: WidgetSnapshot.Usage) -> some View {
        VStack(alignment: .leading, spacing: PadzySpace.xs) {
            if let tokens = usage.todayTokens {
                let period = entry.snapshot.isUsageDay(at: entry.date)
                    ? "today" : "on \(usage.day.formatted(.dateTime.month(.abbreviated).day()))"
                Text(TokenFormatter.format(tokens))
                    .font(.title.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .accessibilityLabel("\(tokens.formatted()) tokens \(period)")
                Text("Tokens \(period)")
                    .font(.caption)
                    .accessibilityHidden(true)
                cost(usage.todayUSD)
                if usage.isEstimated {
                    Text("Estimated from local logs").font(.caption2)
                }
            } else {
                Text("Waiting for today’s usage").font(.headline)
            }
            if stale {
                Text("Updated \(usage.observedAt, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))")
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            if entry.snapshot.issue != nil { issueMessage }
        }
        .foregroundStyle(stale ? secondaryInk : ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cost(_ usd: Double?) -> some View {
        Text(usd.map { "\($0.formatted(.currency(code: "USD"))) est. API" } ?? "API cost unavailable")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(secondaryInk)
    }

    private var issueMessage: some View {
        VStack(alignment: .leading, spacing: PadzySpace.xs) {
            Text(statusText)
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Text(action)
                    .font(.caption)
                    .underline()
            }
        }
    }

    private var statusText: String {
        switch entry.snapshot.issue?.kind {
        case .signIn: return "Sign in again"
        case .unreachable: return "Couldn't reach \(entry.snapshot.issue?.provider ?? "provider")"
        case .cooldown: return "Paused, will retry"
        case .cache, nil: return "Can’t read usage"
        }
    }

    private var action: String? {
        switch entry.snapshot.issue?.kind {
        case .signIn: return "Open setup"
        case .unreachable: return "Retry"
        case .cache: return "Open Tokei"
        case .cooldown, nil: return nil
        }
    }

    private var destination: String {
        switch entry.snapshot.issue?.kind {
        case .signIn: return "setup"
        case .unreachable: return "retry"
        default: return "open"
        }
    }
}

private struct WidgetWeeklyUsage: View {
    let tokens: [Int]?
    let topModel: String?
    let ink: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.xs) {
            Text("Last 7 days").font(.caption.weight(.semibold))
            if let tokens, let maximum = tokens.max(), maximum > 0 {
                HStack(alignment: .bottom, spacing: PadzySpace.xs) {
                    ForEach(tokens.indices, id: \.self) { index in
                        RoundedRectangle(cornerRadius: PadzyRadius.cell)
                            .fill(barColor)
                            .frame(height: barHeight(tokens[index], maximum: maximum))
                    }
                }
                .frame(height: PadzySpace.xxxl, alignment: .bottom)
                .widgetAccentable()
                .accessibilityLabel("Daily tokens, oldest first")
                .accessibilityValue(tokens.map { $0.formatted() }.joined(separator: ", "))
            } else {
                Text("No daily totals").font(.caption)
            }
            if let topModel {
                Text("Top model · \(ModelKeyName(topModel).name)")
                    .font(.caption)
                    .lineLimit(2)
            }
        }
        .foregroundStyle(ink)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var barColor: Color { colorScheme == .dark ? PadzyTheme.accent : Color(hex: "BC2450") }

    private func barHeight(_ value: Int, maximum: Int) -> CGFloat {
        max(1, CGFloat(value) / CGFloat(maximum) * PadzySpace.xxxl)
    }
}

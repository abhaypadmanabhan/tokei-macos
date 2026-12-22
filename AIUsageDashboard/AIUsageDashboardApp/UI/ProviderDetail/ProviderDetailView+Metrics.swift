import SwiftUI
import AIUsageDashboardCore

// The drill-in's measured sections — quota windows, daily history, token split. Kept
// beside the view for the same reason the Accounts section is: `ProviderDetailView.swift`
// stays the surface and its layout, these are the panels it arranges.

extension ProviderDetailView {
    // MARK: 6 · Quota windows

    var quotaWindowsSection: some View {
        // One clock for every row, so two windows never disagree about "now" mid-render.
        let now = Date()
        let rows = nonCreditsWindows.map { (window: $0, pace: pace($0, now: now)) }
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeading("Quota windows")
            if nonCreditsWindows.contains(where: { $0.bucketKey == SharedQuotaPool.superGrokBucketKey }) {
                Text(SharedQuotaPool.members)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink3)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    quotaRow(row.window, pace: row.pace, now: now)
                }
            }
            if quota.familyDisclosure == SharedQuotaPool.unknownNotice {
                Text(SharedQuotaPool.unknownNotice)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink3)
            }
            if let extra = extraUsageWindow {
                ExtraUsageRow(window: extra)
                    .padding(.top, rows.isEmpty ? 0 : 10)
            }
            if rows.contains(where: { $0.pace != nil }) {
                HStack(spacing: 8) {
                    Rectangle()
                        .fill(PadzyTheme.ink2)
                        .frame(width: 1.5, height: 14)
                    Text("Tick marks how much of the window has passed")
                        .font(.sans(size: 15))
                        .foregroundColor(PadzyTheme.ink4)
                }
                .padding(.top, 6)
            }
        }
    }

    private func quotaRow(_ window: QuotaWindow, pace: QuotaPace?, now: Date) -> some View {
        // A window can be present and still carry no `used` — `nonCreditsWindows` filters on
        // confidence, not on having a number. Rendering `?? 0` printed a confident "0%" over
        // an empty bar, which reads as measured headroom; every other unmeasured value on
        // this surface shows an em dash.
        let known = usedPercent(window)
        let pct = known ?? 0

        return HStack(alignment: .top, spacing: 14) {
            Text(windowDisplayName(window))
                .font(.sans(size: 12.5))
                .foregroundColor(PadzyTheme.ink3)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 88, maxWidth: 140, alignment: .leading)
                .frame(height: 18)

            VStack(alignment: .leading, spacing: 8) {
                quotaFillBar(pct: pct, elapsedPercent: pace?.elapsedPercent)
                    .frame(height: 18)
                if let pace { PaceLine(pace: pace, resetAt: window.resetAt, now: now) }
            }
            .frame(minWidth: 120, maxWidth: .infinity)

            Text(known.map { "\(Int($0.rounded()))%" } ?? "\u{2014}")
                .font(.mono(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink)
                .frame(width: 44, height: 18, alignment: .trailing)
                .rollingNumber(known, reduceMotion: reduceMotion)

            resetCountdown(window.resetAt)
                .frame(width: 92, height: 18, alignment: .trailing)
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(quotaRowAccessibilityLabel(window, pct: pct, pace: pace))
    }

    private func quotaRowAccessibilityLabel(_ window: QuotaWindow, pct: Double, pace: QuotaPace?) -> String {
        let base = "\(windowDisplayName(window)) \(Int(pct.rounded())) percent used"
        guard let pace else { return base }
        let forecast = PaceCopy.forecast(pace, resetAt: window.resetAt, now: Date())
        return "\(base). \(PaceCopy.accessibility(pace, forecast: forecast))"
    }

    private func quotaFillBar(pct: Double, elapsedPercent: Double?) -> some View {
        let clamped = max(0, min(100, pct))
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PadzyTheme.muted.opacity(0.3))
                    .frame(height: 6)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PadzyTheme.quotaColor(pct))
                    .frame(width: geo.size.width * CGFloat(clamped / 100.0), height: 6)
                    .animation(LiveNumberMotion.animation(reduceMotion: reduceMotion), value: clamped)
                if let elapsedPercent {
                    ElapsedTick(elapsedPercent: elapsedPercent, width: geo.size.width, height: 14)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private func resetCountdown(_ resetAt: Date?) -> some View {
        if let resetAt {
            // Static under Reduce Motion, and while the dashboard is off screen (WP-C AC 4):
            // the retained drill-in must not keep a 1 Hz schedule alive.
            if reduceMotion || !dashboardVisible {
                countdownLabel(resetCountdownText(until: resetAt, now: Date()))
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    countdownLabel(resetCountdownText(until: resetAt, now: context.date))
                }
            }
        } else {
            countdownLabel("\u{2014}")
        }
    }

    private func countdownLabel(_ text: String) -> some View {
        Text(text)
            .font(.mono(size: 11))
            .monospacedDigit()
            .foregroundColor(PadzyTheme.ink4)
            .lineLimit(1)
    }

    private func resetCountdownText(until date: Date, now: Date) -> String {
        let interval = date.timeIntervalSince(now)
        guard interval > 0 else { return "NOW" }
        let totalSeconds = Int(interval)
        let totalHours = totalSeconds / 3_600
        if totalHours >= 24 { return "\(totalHours / 24)d \(totalHours % 24)h" }
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        if totalHours > 0 {
            return String(format: "%02d:%02d:%02d", totalHours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: 7 · Daily history

    var dailyHistorySection: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading(UsageAnalytics.dailyHistoryTitle(for: historyRange))
            if trend.count >= 2 {
                LineTrendChart(points: trend, tint: AgentTint.color(snapshot.providerID))
                    .frame(height: 150)
            } else {
                Text("No local token history yet.")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink4)
            }
        }
    }

    // MARK: 8 · Token split

    private var todaySplitSegments: [(name: String, value: Int, shade: Color)] {
        let today = snapshot.todayUsage
        // Every category `TokenUsage.totalTokens` counts, in one monotonic ink ramp, so the
        // bar sums to today's headline. Cache reads are not in the headline (issue #80); they
        // get their own line under the bar.
        let defs: [(String, Int?, Color)] = [
            ("Input", today.inputTokens, PadzyTheme.ink2),
            ("Cache write", today.cacheCreationTokens, PadzyTheme.ink4),
            ("Reasoning", today.reasoningTokens, PadzyTheme.ink5),
            ("Output", today.outputTokens, Color(hex: "37373E"))
        ]
        return defs.compactMap { name, value, shade in
            guard let value, value > 0 else { return nil }
            return (name, value, shade)
        }
    }

    var hasSplit: Bool { !todaySplitSegments.isEmpty }

    var tokenSplitSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionHeading("Today's token split")
            if hasSplit {
                let segments = todaySplitSegments
                let total = max(1, segments.reduce(0) { $0 + $1.value })
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                            Rectangle()
                                .fill(segment.shade)
                                .frame(width: geo.size.width * CGFloat(Double(segment.value) / Double(total)))
                                .animation(
                                    LiveNumberMotion.animation(reduceMotion: reduceMotion),
                                    value: Double(segment.value) / Double(total)
                                )
                        }
                    }
                }
                .frame(height: 10)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

                FlowLayout(hSpacing: 24, vSpacing: 10) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        splitLegendItem(segment, total: total)
                    }
                }
                cacheReadLine
            } else if (snapshot.todayUsage.cacheReadTokens ?? 0) > 0 {
                // A cache-read-only day has no new-work split, but its reads still show.
                cacheReadLine
            } else {
                HStack(spacing: 12) {
                    Text("\u{2014}")
                        .font(.mono(size: 16))
                        .foregroundColor(PadzyTheme.ink5)
                    Text("Only aggregate totals available — no per-type split.")
                        .font(.sans(size: 13))
                        .foregroundColor(PadzyTheme.ink4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var cacheReadLine: some View {
        if let cacheReads = snapshot.todayUsage.cacheReadTokens, cacheReads > 0 {
            Text("Plus \(TokenFormatter.format(cacheReads)) cache reads, not counted above")
                .font(.sans(size: 13))
                .foregroundColor(PadzyTheme.ink4)
                .rollingNumber(Double(cacheReads), reduceMotion: reduceMotion)
        }
    }

    private func splitLegendItem(_ segment: (name: String, value: Int, shade: Color), total: Int) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(segment.shade)
                .frame(width: 8, height: 8)
            Text(segment.name)
                .font(.sans(size: 12.5))
                .foregroundColor(PadzyTheme.ink3)
            Text(TokenFormatter.format(segment.value))
                .font(.mono(size: 13.5))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink)
                .rollingNumber(Double(segment.value), reduceMotion: reduceMotion)
            Text(String(format: "%.1f%%", Double(segment.value) / Double(total) * 100))
                .font(.mono(size: 13.5))
                .monospacedDigit()
                .foregroundColor(PadzyTheme.ink5)
                .rollingNumber(Double(segment.value) / Double(total) * 100, reduceMotion: reduceMotion)
        }
        .fixedSize()
    }
}

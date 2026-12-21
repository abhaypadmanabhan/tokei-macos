import Foundation

/// A clock-injected plan for the next task. Token-priced balances never enter it.
/// All surfaces consume this order; unknown readings are separate from usable rows.
public struct RoutePlan: Sendable, Equatable {
    public enum Disposition: String, Sendable, Equatable { case ready, avoid }

    public struct Row: Sendable, Equatable, Identifiable {
        public let id: String
        public let providerID: ProviderID
        public let providerName: String
        public let accountLabel: String?
        public let windowType: QuotaWindowType
        public let windowLabel: String?
        public let remainingPercent: Double
        public let resetAt: Date?
        public let secondsToReset: TimeInterval?
        public let paceState: QuotaPace.State?
        public let disposition: Disposition
        public let reason: String
        public let validUntil: Date
        public let expiringAt: Date?
    }

    public struct Unknown: Sendable, Equatable, Identifiable {
        public let id: String
        public let providerID: ProviderID
        public let accountLabel: String?
        public let reason: String
    }

    public let generatedAt: Date
    public let rows: [Row]
    public let unknown: [Unknown]
    public var recommendation: Row? { rows.first.flatMap { $0.disposition == .ready ? $0 : nil } }

    public static func make(
        snapshots: [ProviderSnapshot], now: Date, excludedProviders: Set<ProviderID> = []
    ) -> RoutePlan {
        var ranked: [(Row, Priority)] = []
        var unknown: [Unknown] = []
        for snapshot in snapshots where !excludedProviders.contains(snapshot.providerID) {
            let accounts = snapshot.accounts ?? []
            if accounts.isEmpty {
                append(snapshot: snapshot, windows: snapshot.quotaWindows, id: snapshot.providerID.rawValue,
                       label: nil, eligible: true, now: now, ranked: &ranked, unknown: &unknown)
            } else {
                for (index, account) in accounts.enumerated() {
                    let label = accounts.count > 1 ? plainAccountLabel(account.label, index: index) : nil
                    append(snapshot: snapshot, windows: account.quotaWindows,
                           id: "\(snapshot.providerID.rawValue):\(index + 1)", label: label,
                           eligible: AccountQuotaDecision.evaluate(account, providerID: snapshot.providerID, now: now).isEligible,
                           now: now, ranked: &ranked, unknown: &unknown)
                }
            }
        }
        ranked.sort { precedes($0.1, $1.1) }
        return RoutePlan(generatedAt: now, rows: ranked.map(\.0), unknown: unknown.sorted { $0.id < $1.id })
    }

    // Shared with RouteTargetPolicy and account headline selection so reported
    // window durations and tie breaking have the same meaning on every surface.
    struct Priority {
        let avoid: Bool
        let waste: ExpiringHeadroom?
        let expiringAt: Date?
        let roomRelativeToPace: Double
        let remainingPercent: Double
        let tie: String
    }

    static func priority(providerID: ProviderID, windows: [QuotaWindow], tie: String, now: Date) -> Priority {
        let limits = bindingWindows(in: windows, providerID: providerID)
        let peak = bindingWindow(in: limits)
        let used = peak.flatMap(UtilizationEngine.usedPercent(from:)) ?? 100
        let projectedPace = peak.flatMap {
            QuotaPace(usedPercent: used, windowType: $0.type, windowDuration: $0.windowDuration, resetAt: $0.resetAt, now: now)
        }
        let snapshot = ProviderSnapshot(providerID: providerID, displayName: providerID.rawValue,
                                        authStatus: .authenticated, quotaWindows: limits,
                                        todayUsage: .unavailable, weekUsage: .unavailable)
        let expiring = 100 - used >= ExpiringHeadroomFinder.Policy.standard.minimumUnusedPercent
            ? ExpiringHeadroomFinder.find(in: [snapshot], now: now).first?.resetAt : nil
        // A roomy window cannot spend more than the tightest pool leaves.
        let waste = 100 - used >= ExpiringHeadroomFinder.Policy.standard.minimumUnusedPercent
            ? MorningBriefing.candidates(snapshots: [snapshot], now: now).first : nil
        return Priority(avoid: used >= RouteTargetPolicy.agent.avoidThreshold, waste: waste, expiringAt: expiring,
                        roomRelativeToPace: (projectedPace?.elapsedPercent ?? 0) - used,
                        remainingPercent: 100 - used, tie: tie)
    }

    static func precedes(_ lhs: Priority, _ rhs: Priority) -> Bool {
        if lhs.avoid != rhs.avoid { return !lhs.avoid }
        if !lhs.avoid {
            if (lhs.waste != nil) != (rhs.waste != nil) { return lhs.waste != nil }
            if let left = lhs.waste, let right = rhs.waste {
                if left.unusedPercent != right.unusedPercent { return left.unusedPercent > right.unusedPercent }
                if left.resetAt != right.resetAt { return left.resetAt < right.resetAt }
            }
        }
        if !lhs.avoid, lhs.expiringAt != rhs.expiringAt {
            return (lhs.expiringAt ?? .distantFuture) < (rhs.expiringAt ?? .distantFuture)
        }
        if lhs.roomRelativeToPace != rhs.roomRelativeToPace { return lhs.roomRelativeToPace > rhs.roomRelativeToPace }
        if lhs.remainingPercent != rhs.remainingPercent { return lhs.remainingPercent > rhs.remainingPercent }
        return lhs.tie < rhs.tie
    }

    static func isPlanWindow(_ window: QuotaWindow) -> Bool {
        [.session, .fiveHour, .daily, .weekly, .monthly].contains(window.type)
            && !window.isInformationalCredits && !window.isCodexIndividualLimit
    }

    /// Model ceilings constrain an existing flat-rate pool; credit balances do not.
    /// Codex may emit an empty non-weekly shell alongside a real weekly plan.
    static func bindingWindows(in windows: [QuotaWindow], providerID: ProviderID) -> [QuotaWindow] {
        windows.filter { isBindingWindow($0, providerID: providerID) }
    }

    static func isBindingWindow(_ window: QuotaWindow, providerID: ProviderID) -> Bool {
        !window.isInformationalCredits && (isPlanWindow(window) || window.type == .perModel || window.isCodexIndividualLimit)
            && (providerID != .codex || window.type == .weekly || UtilizationEngine.usedPercent(from: window) != nil)
    }

    static func bindingWindow(in windows: [QuotaWindow]) -> QuotaWindow? {
        windows.enumerated().max { lhs, rhs in
            let left = UtilizationEngine.usedPercent(from: lhs.element) ?? 100
            let right = UtilizationEngine.usedPercent(from: rhs.element) ?? 100
            return left == right ? lhs.offset > rhs.offset : left < right
        }?.element
    }

    /// The common numeric, trust and expiry boundary for rows, policy and accounts.
    /// The existing account contract additionally requires a known observation time.
    static func hasTrustedCoverage(
        windows: [QuotaWindow], providerID: ProviderID, now: Date,
        policy: RouteTargetPolicy = .agent, requiresObservationTime: Bool = false
    ) -> Bool {
        guard windows.contains(where: isPlanWindow) else { return false }
        return windows.allSatisfy { window in
            guard let used = window.used ?? window.remaining.map({ (window.limit ?? 0) - $0 }), used.isFinite,
                  let limit = window.limit, limit.isFinite, limit > 0,
                  let utilization = Utilization(window: window, providerID: providerID),
                  !requiresObservationTime || window.observedAt != nil else { return false }
            return policy.isRoutable(utilization, now: now)
                && (window.resetAt.map { $0 > now } ?? true)
        }
    }

    private static func append(
        snapshot: ProviderSnapshot, windows: [QuotaWindow], id: String, label: String?, eligible: Bool,
        now: Date, ranked: inout [(Row, Priority)], unknown: inout [Unknown]
    ) {
        let limits = bindingWindows(in: windows, providerID: snapshot.providerID)
        // No plan windows means there is no flat-rate plan to recommend, even if the
        // provider reports tokens or a purchasable credit balance.
        guard limits.contains(where: isPlanWindow) else { return }
        guard eligible, hasTrustedCoverage(windows: limits, providerID: snapshot.providerID, now: now),
              let peak = bindingWindow(in: limits) else {
            unknown.append(Unknown(id: id, providerID: snapshot.providerID, accountLabel: label,
                                   reason: "A fresh, confirmed plan reading is unavailable."))
            return
        }
        let order = priority(providerID: snapshot.providerID, windows: limits, tie: tieKey(snapshot.providerID, id), now: now)
        let pace = QuotaPace(window: peak, now: now)
        let expiry = ([now.addingTimeInterval(AgentSnapshot.stalenessThreshold)] + limits.flatMap {
            [$0.observedAt?.addingTimeInterval(RouteTargetPolicy.agent.maxRoutableAge), $0.resetAt].compactMap { $0 }
        }).min() ?? now
        let reason: String
        if order.avoid {
            reason = "Avoid this plan because only \(Int(order.remainingPercent.rounded()))% remains in its tightest window."
        } else if let waste = order.waste, order.expiringAt == nil {
            reason = "\(Int(waste.unusedPercent.rounded()))% unused, resets in "
                + "\(AgentSnapshot.compactDuration(waste.resetAt.timeIntervalSince(now)))."
        } else if let reset = order.expiringAt {
            reason = "Use this plan before unused capacity resets in \(AgentSnapshot.compactDuration(reset.timeIntervalSince(now)))."
        } else if pace?.state == .behind {
            reason = "This plan has room to spare relative to its pace."
        } else {
            reason = "This plan has \(Int(order.remainingPercent.rounded()))% left in its tightest window."
        }
        ranked.append((Row(id: id, providerID: snapshot.providerID, providerName: providerName(snapshot.providerID),
                           accountLabel: label, windowType: peak.routingWindowType,
                           windowLabel: peak.label.flatMap { AgentBurnWindow.isPlainLabel($0) ? $0 : nil },
                           remainingPercent: order.remainingPercent, resetAt: peak.resetAt,
                           secondsToReset: peak.resetAt.map { max(0, $0.timeIntervalSince(now)) }, paceState: pace?.state,
                           disposition: order.avoid ? .avoid : .ready, reason: reason,
                           validUntil: expiry, expiringAt: order.expiringAt ?? order.waste?.resetAt), order))
    }

    private static func plainAccountLabel(_ value: String, index: Int) -> String {
        AgentBurnWindow.isPlainLabel(value) && !value.contains("/") ? value : "account \(index + 1)"
    }

    static func tieKey(_ provider: ProviderID, _ suffix: String) -> String {
        "\(ProviderID.allCases.firstIndex(of: provider) ?? 99):\(suffix)"
    }

    private static func providerName(_ id: ProviderID) -> String {
        switch id {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Grok Build"
        case .antigravity: return "Antigravity"
        case .cline: return "Cline"
        case .opencode: return "opencode"
        case .gemini: return "Gemini"
        case .copilot: return "Copilot"
        case .grok: return "Grok"
        }
    }
}

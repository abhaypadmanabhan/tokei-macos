import SwiftUI
import AIUsageDashboardCore

/// One agent's monthly plan price. Mono numerals in a `$`-prefixed, `/mo`-suffixed
/// field on `PadzyTheme.statusBar`; committed on blur/submit (never per keystroke).
/// Empty input clears the key — blank is "unset", distinct from "$0", and only
/// `nil` says the former, so the Value pane can tell them apart. Unparseable input
/// reverts to the stored value rather than writing garbage.
///
/// A preset menu (when the provider has a known catalog) prefills the field on
/// selection — an explicit pick commits immediately, same as typing. A `detected`
/// plan (best-effort, from `PlanDetector`) only ever prefills an *unset* field: the
/// row shows it badged and un-persisted until the user actually interacts with the
/// field (focuses it) — closing the drawer without touching it writes nothing, so
/// detection can never silently overwrite or fabricate a value (#51).
struct PlanCostDrawerRow: View {
    let providerID: ProviderID
    let displayName: String
    let store: MaxxerPlanCostStore
    let detected: DetectedPlan?
    var focusOnOpen = false

    @State private var text: String = ""
    @State private var hasInteracted = false
    @FocusState private var isFocused: Bool

    private var presets: [PlanPreset] { PlanPresetCatalog.presets(for: providerID.rawValue) }

    /// `nil` once a value is saved — detection never overwrites it.
    private var suggestion: DetectedPlan? {
        PlanDetector.suggestedPlan(existingValue: store.monthlyUSD(for: providerID.rawValue), detected: detected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                ProviderIcon(provider: providerID, size: 16)
                    .accessibilityHidden(true)

                Text(displayName)
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if !presets.isEmpty {
                    presetMenu
                }
                // The field keeps its natural width ("$ 400.00 /mo"); the agent name gives way.
                priceField
                    .fixedSize()
            }

            if let suggestion {
                detectedCaption(suggestion)
            }
        }
        .onAppear {
            text = Self.fieldText(store.monthlyUSD(for: providerID.rawValue) ?? suggestion?.monthlyUSD)
        }
        .task(id: focusOnOpen) {
            guard focusOnOpen else { return }
            // The drawer mounts and scrolls to this row in the same update. Focus
            // after that presentation has settled; onAppear runs before attachment.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            isFocused = true
        }
        .onChange(of: isFocused) { _, focused in
            if focused {
                hasInteracted = true
            } else {
                commit()
            }
        }
        // The drawer can be torn down without a focus change firing.
        .onDisappear { commit() }
    }

    private var priceField: some View {
        HStack(spacing: 3) {
            Text("$")
                .font(.mono(size: 11))
                .foregroundColor(text.isEmpty ? PadzyTheme.ink5 : PadzyTheme.ink2)
            TextField("unset", text: $text)
                .textFieldStyle(.plain)
                .font(.mono(size: 11))
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundColor(PadzyTheme.ink)
                .frame(width: 50)
                .focused($isFocused)
                .onSubmit { commit() }
                .accessibilityLabel("\(displayName) monthly plan cost in US dollars")
            Text("/mo")
                .font(.mono(size: 10))
                .foregroundColor(PadzyTheme.ink5)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .fill(PadzyTheme.statusBar)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                .stroke(isFocused ? PadzyTheme.accent : PadzyTheme.border2, lineWidth: 1)
        )
    }

    /// Known-plan picker — a plain chip menu, not a text hint, so it stays legible
    /// in the drawer's tight width. Selecting an entry is an explicit user action
    /// (like typing a price) and commits immediately.
    private var presetMenu: some View {
        Menu {
            ForEach(presets) { preset in
                Button("\(preset.label) · $\(Self.fieldText(preset.monthlyUSD))/mo") {
                    applyPreset(preset.monthlyUSD)
                }
            }
        } label: {
            // A pull-down beside the field, symbol only, so the agent's name keeps the room.
            Label("\(displayName) plan presets", systemImage: "list.bullet")
                .labelStyle(.iconOnly)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(PadzyTheme.ink3)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Plan presets")
        .accessibilityLabel("\(displayName) plan presets")
    }

    /// Subtle disclosure for an un-persisted detected suggestion — never a second accent
    /// hue, one plain sentence naming its source.
    private func detectedCaption(_ plan: DetectedPlan) -> some View {
        HStack(spacing: 6) {
            Text("Detected from \(plan.source). Edit it, or leave it to confirm.")
                .font(.sans(size: 12))
                .foregroundColor(PadzyTheme.ink4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 34)
        .accessibilityElement(children: .combine)
    }

    private func applyPreset(_ amount: Double) {
        hasInteracted = true
        text = Self.fieldText(amount)
        store.setMonthlyUSD(amount, for: providerID.rawValue)
    }

    private func commit() {
        // An un-persisted detected suggestion the user never touched: leave it
        // alone rather than writing it on a stray blur/teardown.
        guard hasInteracted || suggestion == nil else { return }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty else {
            store.setMonthlyUSD(nil, for: providerID.rawValue)
            text = ""
            return
        }

        let cleaned = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")

        guard let value = Double(cleaned), value.isFinite, value >= 0 else {
            text = Self.fieldText(store.monthlyUSD(for: providerID.rawValue))
            return
        }

        store.setMonthlyUSD(value, for: providerID.rawValue)
        text = Self.fieldText(value)
    }

    /// Plain two-decimal text — no grouping separators, so it survives being read
    /// straight back by `commit()`.
    private static func fieldText(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.2f", value)
    }
}


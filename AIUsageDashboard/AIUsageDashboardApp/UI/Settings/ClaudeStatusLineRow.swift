import AIUsageDashboardCore
import SwiftUI

struct ClaudeStatusLineRow: View {
    let syncedAt: Date?
    let onChange: () -> Void

    @State private var status: ClaudeStatusLine.Status = .off
    @State private var showsWaste = false
    @State private var confirming = false
    @State private var failure: String?
    private let statusLine = ClaudeStatusLine()

    var body: some View {
        VStack(alignment: .leading, spacing: PadzySpace.xs) {
            HStack(spacing: 10) {
                ProviderIcon(provider: .claudeCode, size: 16)
                Text("Claude Code")
                    .font(.sans(size: 13))
                    .foregroundColor(PadzyTheme.ink2)
                Spacer()
                if status == .reconnect {
                    Button("Reconnect") { confirming = true }
                }
                if isEnabled {
                    Button("Turn off") { change(enable: false) }
                        .accessibilityLabel("Turn off Claude plan usage")
                } else {
                    Button("Turn on plan usage") { confirming = true }
                }
            }
            if isEnabled {
                wasteToggle
            }
            Text(failure ?? statusText)
                .font(.sans(size: 11))
                .foregroundColor(PadzyTheme.ink3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 28)
        }
        .task(id: syncedAt) {
            status = statusLine.status()
            showsWaste = statusLine.showsWaste
        }
        .confirmationDialog("Turn on Claude plan usage?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Turn on plan usage") { change(enable: true) }
        } message: {
            Text("Tokei adds a command to your default Claude Code profile and keeps your existing status line. "
                + "It saves plan percentages and reset times on this Mac.")
        }
    }

    private var wasteToggle: some View {
        Toggle("Show plans going to waste in Claude Code", isOn: Binding(
                    get: { showsWaste }, set: { value in
                        do {
                            try statusLine.setShowsWaste(value)
                            showsWaste = statusLine.showsWaste
                            failure = nil
                        } catch {
                            failure = "Couldn’t update Claude Code’s status line. Try again."
                        }
                    }
                ))
                .font(.sans(size: 11))
                .padding(.leading, 28)
    }

    private var isEnabled: Bool {
        switch status {
        case .waiting, .received, .reconnect: return true
        case .off, .unavailable: return false
        }
    }

    private var statusText: String {
        switch status {
        case .off: return "Get plan usage from your default Claude Code profile."
        case .waiting: return "Send a message in Claude Code to get your first reading."
        case .received(let date): return "Last new reading \(date.formatted(.dateTime.month().day().hour().minute()))"
        case .reconnect: return "Reconnect to update plan usage for your current Claude Code setup."
        case .unavailable: return "Open Claude Code’s user settings and check its status line."
        }
    }

    private func change(enable: Bool) {
        do {
            if enable {
                let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tokei")
                try statusLine.enable(helper: helper)
            } else {
                try statusLine.disable()
            }
            failure = nil
            status = statusLine.status()
            showsWaste = statusLine.showsWaste
            onChange()
        } catch let error as LocalizedError {
            failure = error.errorDescription ?? "Couldn’t update Claude Code settings. Try again."
        } catch {
            failure = "Couldn’t update Claude Code settings. Try again."
        }
    }
}

import AppKit
import SwiftUI
import AIUsageDashboardCore

/// "Sign in with ChatGPT" under the Codex live-quota switch. Codex keeps the login in
/// Tokei's own folder; this row only shows the link, the one-time code and the plan.
/// With the switch off it never starts Codex or contacts ChatGPT; it can still remove a
/// stored login from this Mac.
struct CodexSignInRow: View {
    let onChange: () -> Void
    var signIn = CodexSignIn()

    private enum Phase: Equatable {
        case checking, off, noCLI, signedOut, expired
        case waiting(CodexSignIn.DeviceCode?)
        case signedIn(CodexSignIn.Account)
    }

    /// The same key `CodexProvider` reads; the App registers its on-by-default value.
    @AppStorage(CodexProvider.liveQuotaEnabledKey) private var liveQuotaOn = false
    @State private var phase: Phase = .checking
    @State private var problem: String?
    @State private var login: Task<Void, Never>?
    @State private var hasStoredLogin = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
            if let problem {
                caption(problem)
            }
        }
        .padding(.leading, 28)
        .task(id: liveQuotaOn) { await refresh() }
        .onDisappear { login?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .checking:
            caption("Checking your Codex sign-in")
        case .off:
            localRemovalRow("Live quota is off, so Tokei won't sign in to ChatGPT.")
        case .noCLI:
            localRemovalRow(CodexSignIn.Failure.missingCLI.message ?? "")
        case .signedOut, .expired:
            HStack(spacing: 8) {
                primary("Sign in with ChatGPT") { start() }
                Spacer(minLength: 8)
            }
            caption(phase == .expired
                ? "Your ChatGPT sign-in expired. Until you sign in again, Tokei uses your Codex CLI login."
                : "Using your Codex CLI login. Sign in here to read your whole account's quota.")
        case .waiting(let code):
            waitingRows(code)
        case .signedIn(let account):
            HStack(spacing: 8) {
                Text(account.label)
                    .font(.sans(size: 12, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink2)
                Spacer(minLength: 8)
                action("Sign out") { Task { await signOut(revoke: true) } }
            }
        }
    }

    /// Off or no CLI: explain, and keep a way to delete a stored login without the network.
    @ViewBuilder private func localRemovalRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            caption(text)
            Spacer(minLength: 8)
            if hasStoredLogin {
                action("Remove sign-in") { Task { await signOut(revoke: false) } }
                    .help("Deletes Tokei's ChatGPT sign-in from this Mac")
            }
        }
    }

    @ViewBuilder private func waitingRows(_ code: CodexSignIn.DeviceCode?) -> some View {
        if let code {
            caption("Step 1: open the sign-in page and enter this code. "
                + "Step 2: approve Codex there; this row updates by itself.")
            HStack(spacing: 8) {
                Text(code.userCode)
                    .font(.mono(size: 13))
                    .foregroundColor(PadzyTheme.ink)
                    .textSelection(.enabled)
                    .accessibilityLabel("One-time code \(code.userCode)")
                action("Copy code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code.userCode, forType: .string)
                }
            }
            HStack(spacing: 8) {
                primary("Open sign-in page") { NSWorkspace.shared.open(code.verificationURL) }
                Spacer(minLength: 8)
                secondary("Cancel") { login?.cancel() }
            }
            let until = code.expiresAt.formatted(date: .omitted, time: .shortened)
            caption("Tokei waits until \(until), then asks you to start again.")
        } else {
            HStack(spacing: 8) {
                caption("Starting sign-in")
                Spacer(minLength: 8)
                secondary("Cancel") { login?.cancel() }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.sans(size: 11))
            .foregroundColor(PadzyTheme.ink3)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(.plain)
            .font(.sans(size: 11, weight: .semibold))
            .foregroundColor(PadzyTheme.ink)
    }

    /// The one thing to do next: filled with the accent, like Add in the agent drawer.
    private func primary(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .font(.sans(size: 11, weight: .semibold))
                .foregroundColor(PadzyTheme.ground)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: PadzyRadius.control, style: .continuous)
                        .fill(PadzyTheme.accent)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A way out that should not compete with the next step.
    private func secondary(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(title, action: perform)
            .buttonStyle(.plain)
            .font(.sans(size: 11))
            .foregroundColor(PadzyTheme.ink3)
    }

    // MARK: Actions

    private func refresh() async {
        hasStoredLogin = signIn.hasStoredLogin
        guard liveQuotaOn else {
            login?.cancel()
            phase = .off
            return
        }
        guard signIn.isCLIInstalled else {
            phase = .noCLI
            return
        }
        if case .waiting = phase { return }
        phase = .checking
        do {
            switch try await signIn.state() {
            case .signedOut: phase = .signedOut
            case .expired: phase = .expired
            case .signedIn(let account): phase = .signedIn(account)
            }
        } catch {
            phase = .signedOut
            problem = (error as? CodexSignIn.Failure)?.message
        }
    }

    private func start() {
        guard liveQuotaOn else { return }
        problem = nil
        phase = .waiting(nil)
        let signIn = signIn
        login = Task {
            do {
                let account = try await signIn.signIn { code in
                    // Never overwrite a result that has already arrived.
                    Task { @MainActor in if case .waiting = phase { phase = .waiting(code) } }
                }
                phase = .signedIn(account)
                hasStoredLogin = true
                onChange()
            } catch {
                let failure = error as? CodexSignIn.Failure
                problem = failure?.message
                phase = .checking
                await refresh()
            }
        }
    }

    private func signOut(revoke: Bool) async {
        problem = nil
        do {
            try await signIn.signOut(revoke: revoke && liveQuotaOn)
        } catch {
            problem = (error as? CodexSignIn.Failure)?.message
        }
        hasStoredLogin = signIn.hasStoredLogin
        await refresh()
        onChange()
    }
}

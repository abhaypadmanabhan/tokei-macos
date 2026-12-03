import AppKit
import SwiftUI
import AIUsageDashboardCore

/// "Sign in with ChatGPT" under the Codex live-quota switch. Codex keeps the login in
/// Tokei's own folder; this row only shows the link, the one-time code and the plan.
struct CodexSignInRow: View {
    let onChange: () -> Void
    var signIn = CodexSignIn()

    private enum Phase: Equatable {
        case checking, noCLI, signedOut, expired
        case waiting(CodexSignIn.DeviceCode?)
        case signedIn(CodexSignIn.Account)
    }

    @State private var phase: Phase = .checking
    @State private var problem: String?
    @State private var login: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
            if let problem {
                caption(problem)
            }
        }
        .padding(.leading, 28)
        .task { await refresh() }
        .onDisappear { login?.cancel() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .checking:
            caption("Checking your Codex sign-in")
        case .noCLI:
            caption(CodexSignIn.Failure.missingCLI.message ?? "")
        case .signedOut, .expired:
            HStack(spacing: 8) {
                action("Sign in with ChatGPT") { start() }
                Spacer(minLength: 8)
            }
            caption(phase == .expired
                ? "Your ChatGPT sign-in expired. Until you sign in again, Tokei uses your Codex CLI login."
                : "Using your Codex CLI login. Sign in here to read your whole account's quota.")
        case .waiting(let code):
            waitingRow(code)
        case .signedIn(let account):
            HStack(spacing: 8) {
                Text(account.label)
                    .font(.sans(size: 12, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink2)
                Spacer(minLength: 8)
                action("Sign out") { Task { await signOut() } }
            }
        }
    }

    @ViewBuilder private func waitingRow(_ code: CodexSignIn.DeviceCode?) -> some View {
        if let code {
            caption("Open the sign-in page and enter this code:")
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
                action("Open page") { NSWorkspace.shared.open(code.verificationURL) }
                Spacer(minLength: 8)
                action("Cancel") { login?.cancel() }
            }
        } else {
            HStack(spacing: 8) {
                caption("Starting sign-in")
                Spacer(minLength: 8)
                action("Cancel") { login?.cancel() }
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

    // MARK: Actions

    private func refresh() async {
        guard signIn.isCLIInstalled else {
            phase = .noCLI
            return
        }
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
                onChange()
            } catch {
                let failure = error as? CodexSignIn.Failure
                phase = failure == .missingCLI ? .noCLI : .signedOut
                problem = failure?.message
            }
        }
    }

    private func signOut() async {
        problem = nil
        await signIn.signOut()
        phase = .signedOut
        onChange()
    }
}

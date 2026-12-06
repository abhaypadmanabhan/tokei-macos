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
    /// True while a sign-out runs: every credential button waits for it to finish.
    @State private var busy = false
    /// Bumped by each refresh; a check that finishes after a newer one never writes.
    @State private var generation = 0
    /// Whether the browser opened the sign-in page; until then nothing is "waiting".
    @State private var openedPage = false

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
                action(busy ? "Signing out" : "Sign out") { Task { await signOut(revoke: true) } }
            }
            caption("Tokei reads Codex quota through this account on its next refresh. "
                + "If ChatGPT doesn't answer, it keeps using your Codex CLI login.")
        }
    }

    /// Off or no CLI: explain, and keep a way to delete a stored login without the network.
    @ViewBuilder private func localRemovalRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            caption(text)
            Spacer(minLength: 8)
            if hasStoredLogin {
                action(busy ? "Removing" : "Remove sign-in") { Task { await signOut(revoke: false) } }
                    .help("Deletes Tokei's ChatGPT sign-in from this Mac")
            }
        }
    }

    @ViewBuilder private func waitingRows(_ code: CodexSignIn.DeviceCode?) -> some View {
        if let code {
            VStack(alignment: .leading, spacing: 0) {
                step(1, connects: true) {
                    caption("Open the sign-in page and enter this code.")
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
                    primary(openedPage ? "Open sign-in page again" : "Open sign-in page") { openPage(code) }
                }
                step(2, connects: false) {
                    if openedPage {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            caption("Approve Codex there. Waiting for ChatGPT; this row updates by itself.")
                        }
                    } else {
                        caption("Then approve Codex on that page. This row updates by itself.")
                    }
                }
            }
            HStack(spacing: 8) {
                let until = code.expiresAt.formatted(date: .omitted, time: .shortened)
                caption("Tokei waits until \(until), then asks you to start again.")
                Spacer(minLength: 8)
                secondary("Cancel") { login?.cancel() }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                caption("Starting sign-in")
                Spacer(minLength: 8)
                secondary("Cancel") { login?.cancel() }
            }
        }
    }

    /// One numbered step; a line joins it to the next so the order reads at a glance.
    private func step<Content: View>(
        _ number: Int, connects: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 2) {
                Text("\(number)")
                    .font(.sans(size: 10, weight: .semibold))
                    .foregroundColor(PadzyTheme.ink2)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(PadzyTheme.border2, lineWidth: 1))
                if connects {
                    Rectangle().fill(PadzyTheme.border2).frame(width: 1).frame(maxHeight: .infinity)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) { content() }
                .padding(.bottom, connects ? 10 : 0)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Step \(number)")
        }
        .fixedSize(horizontal: false, vertical: true)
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
            .foregroundColor(busy ? PadzyTheme.ink4 : PadzyTheme.ink)
            .disabled(busy)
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

    /// Opens ChatGPT's fixed device page; a browser that will not open is said plainly.
    private func openPage(_ code: CodexSignIn.DeviceCode) {
        if NSWorkspace.shared.open(code.verificationURL) {
            openedPage = true
            problem = nil
        } else {
            problem = "Tokei couldn't open your browser. Go to \(code.verificationURL.absoluteString) "
                + "and enter the code."
        }
    }

    private func refresh() async {
        generation += 1
        let current = generation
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
        let result: Result<CodexSignIn.State, Error>
        do { result = .success(try await signIn.state()) } catch { result = .failure(error) }
        // Live quota switched off, or a newer check started, while this one waited.
        guard current == generation, liveQuotaOn else { return }
        switch result {
        case .success(.signedOut): phase = .signedOut
        case .success(.expired): phase = .expired
        case .success(.signedIn(let account)): phase = .signedIn(account)
        case .failure(let error):
            phase = .signedOut
            problem = (error as? CodexSignIn.Failure)?.message
        }
    }

    private func start() {
        guard liveQuotaOn else { return }
        problem = nil
        openedPage = false
        phase = .waiting(nil)
        let signIn = signIn
        login = Task {
            do {
                let account = try await signIn.signIn { code in
                    // Never overwrite a result that has already arrived.
                    Task { @MainActor in if case .waiting = phase { phase = .waiting(code) } }
                }
                generation += 1
                phase = liveQuotaOn ? .signedIn(account) : .off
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
        guard !busy else { return }
        busy = true
        defer { busy = false }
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

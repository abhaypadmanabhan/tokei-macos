import AppKit
import SwiftUI
import XCTest
@testable import AIUsageDashboardCore

/// Issue #96: one status line per provider row, worded per status (never colour alone), and
/// stale numbers that say how old they are and stay readable.
final class ProviderStatusLineTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let posix = Locale(identifier: "en_US_POSIX")

    private let now = Date(timeIntervalSince1970: 1_763_999_000) // 15:43:20 UTC

    private func line(_ statuses: [AccountQuotaStatus], retryAt: Date? = nil) -> ProviderStatusLine? {
        ProviderStatusLine.line(
            statuses: statuses, provider: "Claude Code", retryAt: retryAt, now: now, locale: posix, timeZone: utc
        )
    }

    func testExpiredCredentialsAsksToSignInAgainWithSetupAction() {
        XCTAssertEqual(line([.expiredCredentials]), ProviderStatusLine(text: "Sign in again", action: .openSetup))
    }

    func testRequestFailedNamesTheProviderAndOffersRetry() {
        XCTAssertEqual(line([.requestFailed]), ProviderStatusLine(text: "Couldn't reach Claude Code", action: .retry))
    }

    func testCooldownSaysWhenItResumes() {
        let fourPM = Date(timeIntervalSince1970: 1_764_000_000) // 2025-11-24 16:00 UTC
        XCTAssertEqual(
            line([.cooldown], retryAt: fourPM), ProviderStatusLine(text: "Paused until 4:00 PM", action: nil)
        )
        // No known time: still words, never a bare colour or an empty line.
        XCTAssertEqual(line([.cooldown]), ProviderStatusLine(text: "Paused, will retry", action: nil))
        // An overdue retry time is not shown as "until" a moment already gone.
        XCTAssertEqual(
            line([.cooldown], retryAt: now.addingTimeInterval(-60)),
            ProviderStatusLine(text: "Paused, will retry", action: nil)
        )
    }

    func testNormalStatesShowNoLine() {
        for status: AccountQuotaStatus in [.eligible, .unknown, .disabled, .noQuotaSource] {
            XCTAssertNil(line([status]), "\(status)")
        }
        XCTAssertNil(line([]))
    }

    /// Several accounts, one line: the state that needs the person most wins.
    func testOneLinePerRowWorstFirst() {
        XCTAssertEqual(line([.eligible, .cooldown, .requestFailed, .expiredCredentials])?.action, .openSetup)
        XCTAssertEqual(line([.cooldown, .requestFailed])?.action, .retry)
    }

    func testSnapshotReadsItsAccounts() {
        let snapshot = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable,
            accounts: [ProviderAccountUsage(
                id: "/a", label: "default", quotaWindows: [], todayUsage: .unavailable, quotaStatus: .requestFailed
            )]
        )
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot)?.text, "Couldn't reach Claude Code")
        XCTAssertNil(ProviderStatusLine.line(for: nil))
    }

    /// The pause names the provider's own deadline (the latest paused account), not the
    /// app's sync clock; an account that is not paused does not lend its time.
    func testCooldownUsesTheProvidersOwnDeadline() {
        func account(_ id: String, _ status: AccountQuotaStatus, retryAt: Date?) -> ProviderAccountUsage {
            ProviderAccountUsage(
                id: id, label: id, quotaWindows: [], todayUsage: .unavailable,
                quotaStatus: status, quotaRetryAt: retryAt
            )
        }
        let deadline = Date().addingTimeInterval(40 * 60)
        let snapshot = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable,
            accounts: [
                account("a", .cooldown, retryAt: deadline.addingTimeInterval(-600)),
                account("b", .cooldown, retryAt: deadline),
                account("c", .eligible, retryAt: deadline.addingTimeInterval(3600))
            ]
        )
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let expected = formatter.string(from: deadline).replacingOccurrences(of: "\u{202F}", with: " ")
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot)?.text, "Paused until \(expected)")
    }

    func testClaudeCooldownCarriesItsDeadline() {
        let until = Date(timeIntervalSince1970: 1_764_000_000)
        let error = ClaudeUsageError.cooldownActive(until: until)
        XCTAssertEqual(ClaudeCodeProvider.quotaStatus(for: error).status, .cooldown)
        XCTAssertEqual(ClaudeCodeProvider.quotaRetryAt(for: error), until)
        XCTAssertNil(ClaudeCodeProvider.quotaRetryAt(for: ClaudeUsageError.rateLimited(retryAfter: nil)))
    }

    func testRetryDeadlineSurvivesTheSavedCache() throws {
        let until = Date(timeIntervalSince1970: 1_764_000_000)
        let account = ProviderAccountUsage(
            id: "/a", label: "default", quotaWindows: [], todayUsage: .unavailable,
            quotaStatus: .cooldown, quotaRetryAt: until
        )
        let decoded = try JSONDecoder().decode(ProviderAccountUsage.self, from: JSONEncoder().encode(account))
        XCTAssertEqual(decoded.quotaRetryAt, until)
    }

    /// A cache an older build saved has no `quotaRetryAt` key; it still loads, keeps its
    /// status, and the status line falls back to "Paused, will retry".
    func testOlderCacheWithoutRetryDeadlineStillLoads() throws {
        let account = ProviderAccountUsage(
            id: "/a", label: "default", quotaWindows: [], todayUsage: .unavailable,
            quotaStatus: .cooldown, quotaRetryAt: Date(timeIntervalSince1970: 1_764_000_000)
        )
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as? [String: Any]
        )
        XCTAssertNotNil(json.removeValue(forKey: "quotaRetryAt"))
        let older = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ProviderAccountUsage.self, from: older)
        XCTAssertEqual(decoded.quotaStatus, .cooldown)
        XCTAssertNil(decoded.quotaRetryAt)
        let snapshot = ProviderSnapshot(
            providerID: .claudeCode, displayName: "Claude Code", authStatus: .authenticated,
            todayUsage: .unavailable, weekUsage: .unavailable, accounts: [decoded]
        )
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot)?.text, "Paused, will retry")
    }

    // MARK: Confidence

    func testConfidenceShowsOnlyBelowHighWithItsSource() {
        XCTAssertNil(ConfidenceSource.caption(.exact))
        XCTAssertNil(ConfidenceSource.caption(.providerReported))
        XCTAssertNil(ConfidenceSource.caption(.localParsed))
        XCTAssertEqual(ConfidenceSource.caption(.estimated), "Estimated from local logs")
        XCTAssertEqual(ConfidenceSource.caption(.unavailable), "No reading from the provider")
    }

    // MARK: Setup

    @MainActor
    func testOpenSetupNamesTheProviderAndClosingForgetsIt() {
        let viewModel = DashboardViewModel()
        viewModel.openSetup(for: .cursor)
        XCTAssertTrue(viewModel.showingSettings)
        XCTAssertEqual(viewModel.settingsFocus, .cursor)
        viewModel.showingSettings = false
        XCTAssertNil(viewModel.settingsFocus)
    }

    // MARK: Stale data

    func testStaleOnlyPastTheRefreshWindow() {
        let now = Date(timeIntervalSince1970: 1_764_000_000)
        let window = SavedAgeCopy.refreshWindow(lowPower: false)
        XCTAssertEqual(window, 300)
        XCTAssertEqual(SavedAgeCopy.refreshWindow(lowPower: true), 1800)
        XCTAssertFalse(SavedAgeCopy.isStale(dataAt: now.addingTimeInterval(-window), now: now, refreshWindow: window))
        // Stale the moment the window passes, with no grace minute.
        let overdue = now.addingTimeInterval(-window - 1)
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: overdue, now: now, refreshWindow: window))
        // No time at all is not "fresh".
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: nil, now: now, refreshWindow: window))
    }

    /// Offline relaunch: an earlier run's saved numbers are marked stale at once, however
    /// recent, until a live sync lands.
    func testSavedNumbersAreStaleUntilALiveSync() {
        let now = Date(timeIntervalSince1970: 1_764_000_000)
        let oneMinuteAgo = now.addingTimeInterval(-60)
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: oneMinuteAgo, showingSaved: true, now: now, refreshWindow: 300))
        XCTAssertFalse(SavedAgeCopy.isStale(dataAt: oneMinuteAgo, showingSaved: false, now: now, refreshWindow: 300))
    }

    func testUpdatedLineUsesRelativeTime() {
        let now = Date(timeIntervalSince1970: 1_764_000_000)
        let twelveMinutesAgo = now.addingTimeInterval(-12 * 60)
        XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: twelveMinutesAgo, now: now), "Updated 12 min ago")
        XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: nil, now: now), "Not updated yet")
    }

    /// Dimmed numbers stay readable: 4.5:1 or better on the popover and dashboard grounds.
    func testStaleInkMeetsFourPointFiveToOne() {
        func luminance(_ color: Color) -> Double {
            let rgb = NSColor(color).usingColorSpace(.sRGB)!
            func channel(_ value: CGFloat) -> Double {
                let linear = Double(value)
                return linear <= 0.040_45 ? linear / 12.92 : pow((linear + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent)
                + 0.0722 * channel(rgb.blueComponent)
        }
        for (name, surface) in [("menuPanel", PadzyTheme.menuPanel), ("ground", PadzyTheme.ground)] {
            let (ink, ground) = (luminance(PadzyTheme.staleInk), luminance(surface))
            XCTAssertGreaterThanOrEqual((max(ink, ground) + 0.05) / (min(ink, ground) + 0.05), 4.5, name)
        }
    }
}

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
        let at = Date(timeIntervalSince1970: 1_764_000_000) // 2025-11-24 16:00 UTC
        XCTAssertEqual(line([.cooldown], retryAt: at), ProviderStatusLine(text: "Paused until 4:00 PM", action: nil))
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
        XCTAssertEqual(ProviderStatusLine.line(for: snapshot, retryAt: nil)?.text, "Couldn't reach Claude Code")
        XCTAssertNil(ProviderStatusLine.line(for: nil, retryAt: nil))
    }

    // MARK: Stale data

    func testStaleOnlyPastTheRefreshWindow() {
        let now = Date(timeIntervalSince1970: 1_764_000_000)
        let window = SavedAgeCopy.refreshWindow(lowPower: false)
        XCTAssertEqual(window, 300)
        XCTAssertEqual(SavedAgeCopy.refreshWindow(lowPower: true), 1800)
        XCTAssertFalse(SavedAgeCopy.isStale(dataAt: now.addingTimeInterval(-window), now: now, refreshWindow: window))
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: now.addingTimeInterval(-window - 61), now: now, refreshWindow: window))
        // No time at all is not "fresh".
        XCTAssertTrue(SavedAgeCopy.isStale(dataAt: nil, now: now, refreshWindow: window))
    }

    func testUpdatedLineUsesRelativeTime() {
        let now = Date(timeIntervalSince1970: 1_764_000_000)
        XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: now.addingTimeInterval(-12 * 60), now: now), "Updated 12 min ago")
        XCTAssertEqual(SavedAgeCopy.updatedLine(dataAt: nil, now: now), "Not updated yet")
    }

    /// Dimmed numbers stay readable: 4.5:1 or better on the popover and dashboard grounds.
    func testStaleInkMeetsFourPointFiveToOne() {
        func luminance(_ color: Color) -> Double {
            let ns = NSColor(color).usingColorSpace(.sRGB)!
            func channel(_ value: CGFloat) -> Double {
                let v = Double(value)
                return v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(ns.redComponent) + 0.7152 * channel(ns.greenComponent)
                + 0.0722 * channel(ns.blueComponent)
        }
        for (name, surface) in [("menuPanel", PadzyTheme.menuPanel), ("ground", PadzyTheme.ground)] {
            let (a, b) = (luminance(PadzyTheme.staleInk), luminance(surface))
            XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, name)
        }
    }
}

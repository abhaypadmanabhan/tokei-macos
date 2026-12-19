import XCTest

/// A second generic focus target replaces the native Button accessibility role with AXUnknown.
/// Keep the keyboard modifier attached to the Button's own focus target.
final class KeyboardAccessibilityTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    private func section(_ source: String, from start: String, to end: String) throws -> String {
        let startRange = try XCTUnwrap(source.range(of: start))
        let endRange = try XCTUnwrap(source.range(of: end, range: startRange.upperBound..<source.endIndex))
        return String(source[startRange.upperBound..<endRange.lowerBound])
    }

    func testPopoverQuotaRowsKeepNamesOnlyInTheAccessibilityLabel() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let quotaRow = try section(menu, from: "private func quotaRow(", to: "private func rowAccessibilityValue(")
        XCTAssertFalse(
            quotaRow.contains("Text(snapshot.displayName)"), "Quota mode is a mark and bar, per the owner decision"
        )
        XCTAssertTrue(
            menu.contains(".accessibilityLabel(snapshot.displayName)"),
            "The provider name must remain available to VoiceOver"
        )
    }

    func testPopoverQuotaValueDoesNotRepeatTheProviderLabel() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let value = try section(
            menu, from: "private func quotaRowAccessibilityLabel(", to: "private func quotaBarColor("
        )
        XCTAssertFalse(value.contains("snapshot.displayName"), "The enclosing row already announces the provider name")
        XCTAssertTrue(value.contains("percent left"), "Quota values state the remaining direction")
        XCTAssertTrue(value.contains("resets in"))
    }

    func testPopoverQuotaAgeCaptionIsVisibleAndSpokenWithoutAProviderName() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let rows = try section(menu, from: "private var agents:", to: "private func providerRow(")
        XCTAssertTrue(rows.contains("if let caption = providerCaption(snapshot)"))
        XCTAssertTrue(rows.contains("Text(caption)"), "the carried gauge must visibly name its age")
        let selection = try section(menu, from: "private func providerCaption(", to: "private var failingRows:")
        let quota = try section(selection, from: "case .quota:", to: "}")
        XCTAssertTrue(quota.contains("quotaCaption(snapshot)"), "Quota must select the same age caption")
        XCTAssertTrue(quota.contains("tightestUtil(snapshot.providerID) == nil ? nil"))
        let spoken = try section(menu, from: "private func rowAccessibilityValue(",
                                 to: "private func quotaRowAccessibilityLabel(")
        XCTAssertTrue(spoken.contains("quotaCaption(snapshot)"), "VoiceOver must receive the same caption")
        XCTAssertTrue(spoken.contains("caption.map"))
        let caption = try section(menu, from: "private func quotaCaption(", to: "private func rowAccessibilityValue(")
        XCTAssertTrue(caption.contains("ConfidenceSource.quotaCaption("))
        XCTAssertFalse(caption.contains("provider:"), "Quota captions omit the provider name")
        XCTAssertFalse(caption.contains("snapshot.displayName"))
    }

    func testPopoverMetricProofIsDebugOnlyAndDefaultsToTokens() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        XCTAssertTrue(menu.contains("@State private var agentMetric: AgentMetric = .tokens"))
        let appearance = try section(menu, from: ".onAppear {", to: ".onDisappear")
        let debug = try section(appearance, from: "#if DEBUG", to: "#endif")
        XCTAssertTrue(debug.contains("if ProofRoute.wantsPopoverQuota { agentMetric = .quota }"))
        let route = try source("App/ProofRoute.swift")
        XCTAssertTrue(route.hasPrefix("#if DEBUG\n"), "Release must not read proof arguments")
        XCTAssertTrue(route.contains("UserDefaults.standard.string(forKey: \"TokeiProofPopoverMetric\") == \"quota\""))
    }

    func testOverviewLensUsesReadableInkAndExposesSelection() throws {
        let overview = try source("UI/Overview/OverviewParts.swift")
        let selector = try section(
            overview, from: "struct OverviewMetricSelector: View", to: "struct DottedUnderline: View"
        )
        // The native control supplies contrast and radio-button selection to VoiceOver.
        XCTAssertTrue(selector.contains("Picker(\"Measure\", selection: $metric"))
        XCTAssertTrue(selector.contains(".pickerStyle(.segmented)"))
        XCTAssertTrue(selector.contains("ForEach(OverviewMetric.allCases)"))
        XCTAssertTrue(selector.contains("Text(option.title).tag(option)"))
        XCTAssertFalse(selector.contains(".foreground"), "Preserve native active and inactive contrast")
        XCTAssertFalse(selector.contains(".accessibilityHidden"))
        XCTAssertFalse(selector.contains(".accessibilityValue"), "Preserve native selection state")
    }

    /// App-only state is exercised by the menu self-test; keep its shortcut wiring from disappearing.
    func testCloseCommandDismissesSettingsBeforeClosingTheDashboard() throws {
        let commands = try source("App/DashboardNavigator.swift")
        let close = try section(
            commands, from: "CommandGroup(replacing: .saveItem)", to: "CommandGroup(replacing: .appSettings)"
        )
        XCTAssertTrue(close.contains("Button(\"Close\")"))
        XCTAssertTrue(close.contains(".keyboardShortcut(\"w\", modifiers: .command)"))
        XCTAssertTrue(close.contains("window.identifier?.rawValue == DashboardWindow.id"))
        XCTAssertTrue(close.contains("viewModel.showingSettings"))
        XCTAssertTrue(close.contains("viewModel.showingSettings = false"))
        XCTAssertTrue(close.contains("else"))
        XCTAssertTrue(close.contains("window.performClose(nil)"))
    }

    func testKeyboardActionKeepsTheNativeButtonFocusTarget() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("AIUsageDashboardApp")
        let source = try String(
            contentsOf: app.appendingPathComponent("UI/Components/KeyboardActivation.swift"), encoding: .utf8
        )
        XCTAssertFalse(source.contains(".focusable("), "a Button already owns its native focus target")
    }
}

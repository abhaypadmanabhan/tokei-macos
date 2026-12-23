import AppKit
import XCTest
import AIUsageDashboardCore

/// Source wiring complements the own-window captures. Pure chart rules run from
/// the production Swift files because the protected project excludes chart UI from CoreTests.
final class DesignPassTests: XCTestCase {
    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    private func source(_ path: String) throws -> String {
        if path == "UI/MenuBar/MenuBarView.swift" {
            return try menuBarSource(at: app.appendingPathComponent(path))
        }
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    func testConnectRowsUseSharedProviderIdentityWithExplicitClientMapping() throws {
        let row = try source("UI/Settings/AgentConnectSection.swift")
        XCTAssertTrue(row.contains("ProviderIcon(provider: providerID(for: client), size: 16)"))
        XCTAssertTrue(row.contains(".accessibilityHidden(true)"))
        for mapping in [
            "case .claude: return .claudeCode", "case .codex: return .codex", "case .cursor: return .cursor"
        ] {
            XCTAssertTrue(row.contains(mapping), mapping)
        }
    }

    func testCaptionCannotChangeTheGaugeChevronCenter() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let start = try XCTUnwrap(menu.range(of: "var agents:"))
        let end = try XCTUnwrap(menu.range(of: "var failingRows:"))
        let rows = String(menu[start.lowerBound..<end.lowerBound])
        let chevron = try XCTUnwrap(rows.range(of: "Image(systemName: \"chevron.right\")"))
        let caption = try XCTUnwrap(rows.range(of: "if let caption = providerCaption(snapshot)"))
        XCTAssertLessThan(chevron.lowerBound, caption.lowerBound, "Caption belongs below the gauge-and-chevron line")
        XCTAssertTrue(rows.contains("HStack(spacing: PadzySpace.s)"))
        XCTAssertTrue(rows.contains("providerRow(snapshot)"))
        XCTAssertFalse(
            rows.contains("HStack {\n                            VStack"),
            "Never wrap caption and gauge beside the chevron"
        )
    }

    func testPaceIsShownOnTheProviderRowOnlyWithOnePhrase() throws {
        let overview = try source("UI/Overview/OverviewView.swift")
        XCTAssertFalse(overview.contains("PaceLine("), "Hero repeats the provider row's pace")
        XCTAssertTrue(try source("UI/Overview/OverviewParts.swift").contains("PaceLine(pace: pace"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(3.5 * 86_400)
        let pace = try XCTUnwrap(QuotaPace(window: QuotaWindow(
            providerID: .codex, type: .weekly, used: 44, limit: 100,
            resetAt: reset, confidence: .providerReported, source: "test"
        ), now: now))
        XCTAssertEqual(PaceCopy.phrase(pace), "6 pts under pace")
        XCTAssertEqual(PaceCopy.compact(pace), PaceCopy.phrase(pace))
    }

    func testEmptyActionUsesTokeiAccentToken() throws {
        let view = try source("UI/Overview/OverviewView.swift")
        let start = try XCTUnwrap(view.range(of: "Button(\"Add a provider\""))
        XCTAssertTrue(view[start.lowerBound...].contains(".buttonStyle(PrimaryButton(isFocused: addProviderFocused))"))
        XCTAssertTrue(view[start.lowerBound...].contains(".focused($addProviderFocused)"))
        let style = try source("UI/Components/PrimaryButton.swift")
        XCTAssertTrue(style.contains("PadzyTheme.accentPressed : PadzyTheme.accent"))
    }

    func testCursorSeriesUsesChromaticThemeTokenWithoutTintingMarks() throws {
        let theme = try source("UI/Components/PadzyTheme.swift")
        XCTAssertTrue(theme.contains("static let cursorSeries = Color(hex: \"61B8C4\")"))
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        XCTAssertTrue(chart.contains("id == .cursor ? PadzyTheme.cursorSeries : AgentTint.color(id)"))
        XCTAssertEqual(chart.components(separatedBy: ".fill(Self.seriesColor(").count - 1, 1)
        XCTAssertTrue(chart.contains("range: providers.map { Self.seriesColor($0) }"))
        let legacy = try source("UI/Components/AgentTint.swift")
        XCTAssertTrue(legacy.contains("case .cursor:      return Color(hex: \"9AA0AA\")"))
        let icon = try source("UI/Components/ProviderIcon.swift")
        XCTAssertTrue(icon.contains(".renderingMode(.original)"))
        XCTAssertFalse(icon.contains("AgentTint"))
    }

    func testAxisUsesCalendarDatesAndMarksTheLastBarToday() throws {
        let labels = try source("UI/Charts/ChartDayLabel.swift")
        let output = try runSwift(labels + """

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 12))!
        for offset in [-29, -1, 0] {
            let day = calendar.date(byAdding: .day, value: offset, to: now)!
            print(ChartDayLabel.relative(day, now: now))
        }
        """)
        XCTAssertEqual(output.split(separator: "\n").map(String.init), ["Nov 8", "Dec 6", "Today"])
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        XCTAssertTrue(chart.contains("AxisMarks(values: axisDates)"), "Automatic ticks can omit Today")
        XCTAssertTrue(chart.contains("days.last?.date"))
    }

    func testCalloutIsInsidePlotAndAboveEveryBar() throws {
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        XCTAssertFalse(
            chart.contains(".overlay(alignment: detail?.prefersLeadingCallout"),
            "Whole-chart overlay overlaps Y labels"
        )
        // The production layout is pure geometry, extracted verbatim, not copied into the test.
        guard let start = chart.range(of: "enum ProviderCalloutLayout {") else {
            return XCTFail("No plot-relative layout; base overlay covers the first bars for Today")
        }
        let layout = String(chart[start.lowerBound...])
        let output = try runSwift("import Foundation\nimport CoreGraphics\n" + layout + """

        for width in [260.0, 600.0, 1000.0] {
            for count in [1, 4, 9] {
                let plot = CGRect(x: 54, y: 10, width: width, height: 220)
                let frame = ProviderCalloutLayout.frame(in: plot, providerCount: count)
                precondition(plot.contains(frame), "Outside plot/Y labels")
                precondition(frame.maxY <= plot.minY + ProviderCalloutLayout.reservedHeight(providerCount: count))
                print("PASS")
            }
        }
        """)
        XCTAssertEqual(output.split(separator: "\n").count, 9)
        XCTAssertTrue(chart.contains(".chartYScale(domain: .automatic(includesZero: true), range: .plotDimension("))
        XCTAssertEqual(chart.components(separatedBy: ".chartYScale(").count - 1, 1,
                       "Separate domain and range modifiers overwrite the reserved shelf")
        XCTAssertTrue(chart.contains("endPadding: ProviderCalloutLayout.reservedHeight"))
        XCTAssertTrue(chart.contains("let plot = geometry[proxy.plotAreaFrame]"))
        XCTAssertTrue(chart.contains("ProviderCalloutLayout.frame(in: plot"))
    }

    private func runSwift(_ code: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tokei-design-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("main.swift")
        let log = folder.appendingPathComponent("output")
        try code.write(to: main, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["TZ=UTC", "/usr/bin/swift", main.path]
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let output = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, output)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

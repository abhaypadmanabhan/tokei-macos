import AppKit
import XCTest

final class DesignRefinementTests: XCTestCase {
    private var app: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("AIUsageDashboardApp")
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    func testShelfKeepsSixtyPercentOfMinimumTrendForOneThroughNineProviders() throws {
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        let start = try XCTUnwrap(chart.range(of: "enum ProviderCalloutLayout {"))
        // Execute the production geometry, including the original API, so the old
        // implementation compiles and fails by height assertions rather than build errors.
        let code = "import Foundation\nimport CoreGraphics\n" + String(chart[start.lowerBound...]) + """

        for count in 1...9 {
            print(ProviderCalloutLayout.reservedHeight(providerCount: count))
        }
        """
        let heights = try runSwift(code).split(separator: "\n").compactMap { Double($0) }
        XCTAssertEqual(heights.count, 9)
        XCTAssertEqual(Set(heights).count, 1, "Provider count must never resize the shelf")
        for (index, shelf) in heights.enumerated() {
            // Conservatively allow only three 16pt legend cells per row, an 8pt
            // row gap, 12pt chart/legend spacing and 24pt for the X axis.
            let rows = ceil(Double(index + 1) / 3)
            let plot = 200 - rows * 16 - (rows - 1) * 8 - 12 - 24
            XCTAssertLessThanOrEqual(shelf, 28)
            XCTAssertGreaterThanOrEqual((plot - shelf) / plot, 0.6, "\(index + 1) providers")
        }
    }

    func testLegendRevealsSelectedValuesWithoutAddingRows() throws {
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        let start = try XCTUnwrap(chart.range(of: "private var legend:"))
        let end = try XCTUnwrap(chart.range(of: "private func day(at"))
        let legend = String(chart[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(legend.contains(".adaptive(minimum: 160)"))
        XCTAssertTrue(legend.contains("if let detail"))
        XCTAssertTrue(legend.contains("detail.providers.first"))
        XCTAssertTrue(legend.contains("TokenFormatter.format("))
        XCTAssertTrue(legend.contains(".frame(height: 16)"), "Selection cannot change row heights")
        XCTAssertTrue(chart.contains("let date = hoveredDay ?? selectedDay"))
        XCTAssertTrue(chart.contains(".accessibilityValue(accessibilitySummary(day))"))
    }

    func testSelectionRuleEndsBelowTheShelf() throws {
        let chart = try source("UI/Charts/ProviderUsageChart.swift")
        let start = try XCTUnwrap(chart.range(of: "RuleMark("))
        let end = try XCTUnwrap(chart.range(of: ".lineStyle(StrokeStyle", range: start.upperBound..<chart.endIndex))
        let rule = chart[start.lowerBound..<end.lowerBound]
        XCTAssertTrue(rule.contains("yStart:"))
        XCTAssertTrue(rule.contains("yEnd:"))
        XCTAssertTrue(rule.contains("days.map(\\.tokens).max()"))
    }

    func testPrimaryButtonOwnsTheFilledHitAreaAndPressedAndFocusStates() throws {
        let url = app.appendingPathComponent("UI/Components/PrimaryButton.swift")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return XCTFail("Missing shared PrimaryButton style; wrapper padding is not clickable")
        }
        let style = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(style.contains("struct PrimaryButton: ButtonStyle"))
        XCTAssertTrue(style.contains("configuration.label"))
        XCTAssertTrue(style.contains("configuration.isPressed"))
        XCTAssertTrue(style.contains(".frame(minHeight: 28)"))
        XCTAssertTrue(style.contains(".contentShape(shape)"))
        XCTAssertTrue(style.contains("PadzyTheme.accent"))
        XCTAssertTrue(style.contains("PadzyTheme.onAccent"))
        XCTAssertTrue(style.contains("isFocused"))
        XCTAssertTrue(style.contains("shape.stroke"))
        let view = try source("UI/Overview/OverviewView.swift")
        let start = try XCTUnwrap(view.range(of: "Button(\"Add a provider\""))
        XCTAssertTrue(view[start.lowerBound...].contains(".buttonStyle(PrimaryButton())"))
    }

    func testRealPrimaryButtonReceivesClicksInItsPaddingAndKeepsTextContrast() throws {
        let url = app.appendingPathComponent("UI/Components/PrimaryButton.swift")
        guard FileManager.default.fileExists(atPath: url.path) else {
            return XCTFail("Missing full-shape primary action")
        }
        let style = try String(contentsOf: url, encoding: .utf8)
        let theme = try source("UI/Components/PadzyTheme.swift")
        let output = try runSwift(theme + "\n" + style + buttonHitScript + buttonContrastScript)
        let values = output.split(separator: "\n").compactMap { Double($0) }
        XCTAssertEqual(values.count, 6, output)
        guard values.count == 6 else { return }
        XCTAssertGreaterThanOrEqual(values[0], 28)
        XCTAssertEqual(Array(values[1...3]), [1, 1, 1], "Left, right and bottom padding must each fire once")
        XCTAssertGreaterThanOrEqual(values[4], 4.7)
        XCTAssertGreaterThan(values[5], values[4], "The distinct pressed fill must preserve text contrast")
    }

    private var buttonHitScript: String {
        """

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        var clicks = 0
        let button = Button("Add a provider") { clicks += 1 }.buttonStyle(PrimaryButton()).fixedSize()
        let host = NSHostingView(rootView: button)
        let size = host.fittingSize
        let window = NSPanel(contentRect: NSRect(x: -2000, y: -2000, width: size.width, height: size.height),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        print(size.height)
        for point in [NSPoint(x: 3, y: size.height / 2), NSPoint(x: size.width - 3, y: size.height / 2),
                      NSPoint(x: size.width / 2, y: 3)] {
            let old = clicks
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil,
                                        eventNumber: 0, clickCount: 1, pressure: 0)!
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1)!
            NSApp.postEvent(up, atStart: true)
            window.sendEvent(down)
            window.sendEvent(up)
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            print(clicks - old)
        }
        window.orderOut(nil)

        """
    }

    private var buttonContrastScript: String {
        """
        func luminance(_ color: Color) -> Double {
            let rgb = NSColor(color).usingColorSpace(.sRGB)!
            func linear(_ c: CGFloat) -> Double {
                let v = Double(c)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.redComponent)
                + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        }
        for fill in [PadzyTheme.accent, PadzyTheme.accentPressed] {
            print((luminance(fill) + 0.05) / (luminance(PadzyTheme.onAccent) + 0.05))
        }

        """
    }

    private func runSwift(_ code: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokei-refinement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("main.swift")
        let log = folder.appendingPathComponent("output")
        try code.write(to: main, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        process.arguments = [main.path]
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let output = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, output)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

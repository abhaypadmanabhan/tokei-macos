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

    func testPrimaryButtonDoesNotInheritTheContainersFocusRing() throws {
        let sessionOutput = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["managername"]
        process.standardOutput = sessionOutput
        try process.run()
        let data = sessionOutput.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            return XCTFail("launchctl managername failed; cannot determine GUI session")
        }
        guard let managerName = String(bytes: data, encoding: .utf8) else { return XCTFail("Invalid session UTF-8") }
        try requireFocusRingAquaSession(managerName: managerName)
        let output = try runSwift(focusRingScript())
        let values = output.split(separator: "\n").compactMap { Int($0) }
        XCTAssertEqual(values.count, 4, output)
        guard values.count == 4 else { return }
        XCTAssertEqual(values[0], 1, "The offscreen panel must be key")
        XCTAssertEqual(values[1], 1, "The container must really have focus")
        XCTAssertGreaterThan(values[2], 100, "The actual accent-filled button must be rendered")
        XCTAssertEqual(values[3], 0, "Container focus must not draw accent pixels outside the button fill")
    }

    func testFocusRingScriptTypeChecksInEverySession() throws {
        _ = try runSwift(focusRingScript(), typeCheck: true)
    }
    private func focusRingScript() throws -> String {
        let theme = try source("UI/Components/PadzyTheme.swift")
        let style = try source("UI/Components/PrimaryButton.swift")
        let overview = try source("UI/Overview/OverviewView.swift")
        let start = try XCTUnwrap(overview.range(of: "// MARK: Quota empty state"),
                                  "Missing quota empty state start marker in OverviewView.swift")
        let end = try XCTUnwrap(overview.range(of: "// MARK: End quota empty state",
                                               range: start.upperBound..<overview.endIndex),
                                "Missing quota empty state end marker in OverviewView.swift")
        let emptyState = String(overview[start.upperBound..<end.lowerBound])
        return theme + "\n" + style + buttonFocusScript + emptyState
    }
    func testFocusRingSessionRequirementRejectsBackgroundAndAllowsAqua() throws {
        // SSH can reach the window server, so a non-nil CGSession dictionary
        // does not imply that the focus-rendering assertions can run (#180).
        XCTAssertThrowsError(try requireFocusRingAquaSession(managerName: "Background\n", session: [:])) { error in
            XCTAssertTrue(error is XCTSkip, "Background must skip the GUI-only pixel test")
        }
        try requireFocusRingAquaSession(managerName: "Aqua\n", session: [:])
    }

    func testFocusRingSessionRequirementSkipsLockedAqua() {
        XCTAssertThrowsError(try requireFocusRingAquaSession(
            managerName: "Aqua", session: ["CGSSessionScreenIsLocked": true]
        )) { error in
            XCTAssertTrue(error is XCTSkip)
            XCTAssertTrue(String(describing: error).contains("screen is locked; focus pixels not checked"))
        }
    }

    func testFocusRingSessionRequirementAllowsUnlockedAqua() throws {
        try requireFocusRingAquaSession(managerName: "Aqua", session: ["CGSSessionScreenIsLocked": false])
    }

    func testFocusRingSessionRequirementAllowsMissingLockState() throws {
        try requireFocusRingAquaSession(managerName: "Aqua", session: [:])
        try requireFocusRingAquaSession(managerName: "Aqua", session: nil)
    }

    private func requireFocusRingAquaSession(
        managerName: String,
        session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]
    ) throws {
        guard managerName.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua" else {
            throw XCTSkip("needs an Aqua launchd session for focus rendering (#180)")
        }
        if session?["CGSSessionScreenIsLocked"] as? Bool == true {
            throw XCTSkip("screen is locked; focus pixels not checked")
        }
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

    private var buttonFocusScript: String {
        """

        final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }
        var containerHasFocus = false
        struct OverviewView: View {
            @FocusState private var addProviderFocused: Bool
            var onAddAgent: () -> Void = {}
            var body: some View { quotaEmptyState }
        }
        struct FocusContainer: View {
            @FocusState private var focused: Bool
            var body: some View {
                OverviewView()
                    .padding(20)
                    .frame(width: 600, height: 200, alignment: .topLeading)
                    .background(PadzyTheme.ground)
                    .focusable()
                    .focused($focused)
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, value in containerHasFocus = value }
            }
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let button = Button("Add a provider") {}.buttonStyle(PrimaryButton()).fixedSize()
        let buttonWidth = NSHostingView(rootView: button).fittingSize.width
        let host = NSHostingView(rootView: FocusContainer())
        let panel = KeyPanel(contentRect: NSRect(x: -3000, y: -3000, width: 600, height: 200),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        // cacheDisplay stores pixels in the display's color space (Display P3 on a
        // wide-gamut screen), but colorAt tags them as Generic RGB, so converting
        // that color to sRGB shifts the accent and misses it. Read the components
        // in the bitmap's own color space, then compare in sRGB, the space the
        // accent hex is defined in.
        let bitmapSpace = bitmap.colorSpace
        guard bitmapSpace.colorSpaceModel == .rgb else {
            fatalError("Focus-ring capture is not RGB (\\(bitmapSpace.colorSpaceModel.rawValue)); "
                + "cannot compare accent pixels")
        }
        var accentPixels = 0
        var outsideFill = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let sample = bitmap.colorAt(x: x, y: y)!
                let color = NSColor(colorSpace: bitmapSpace,
                                    components: [sample.redComponent, sample.greenComponent, sample.blueComponent, 1],
                                    count: 4).usingColorSpace(.sRGB)!
                if color.redComponent > 0.9 && color.greenComponent < 0.35
                    && color.blueComponent > 0.3 && color.blueComponent < 0.55 {
                    accentPixels += 1
                    if CGFloat(x) < 20 * scale || CGFloat(x) >= (20 + buttonWidth) * scale {
                        outsideFill += 1
                    }
                }
            }
        }
        print(panel.isKeyWindow ? 1 : 0)
        print(containerHasFocus ? 1 : 0)
        print(accentPixels)
        print(outsideFill)

        """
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
}

extension DesignRefinementTests {
    func testPlanUsesTheProviderOnlineOfferLine() throws {
        let plan = try source("UI/ProviderDetail/ProviderDetailView+Plan.swift")
        // The hosted OnlineOfferLine test covers observation; this pins the caller to it.
        XCTAssertTrue(plan.contains("OnlineOfferLine(providerID: snapshot.providerID, quota: quota"))
        XCTAssertTrue(plan.contains("ProviderMetadata.liveQuotaEnabledKey(for: providerID)"),
                      "The line must observe the provider's own live-usage setting")
        XCTAssertFalse(plan.contains("showsEnableOnline"), "The offer must not bypass the live-usage setting")
    }

    func testExpandedShortProviderWarningStartsAtLeadingEdge() throws {
        let measurements = try warningMeasurements()
        XCTAssertEqual(measurements.count, 8)
        for measurement in measurements {
            XCTAssertGreaterThan(measurement.pixels, 0, "The warning must contribute visible ink")
            for leading in measurement.leadingEdges {
                XCTAssertLessThan(leading, 40, "Centred warning line (wrapped: \(measurement.wrapped))")
            }
            if measurement.tallLabel {
                XCTAssertGreaterThan(measurement.top, 90, "A tall label must move the warning past the old band")
            }
            if measurement.wrapped {
                XCTAssertGreaterThan(measurement.leadingEdges.count, 1, "The fixture must wrap onto multiple lines")
            }
        }
    }

    private struct WarningMeasurement {
        let leadingEdges: [Double]
        let top: Double
        let pixels: Int
        let tallLabel: Bool
        let wrapped: Bool
    }

    private func warningMeasurements() throws -> [WarningMeasurement] {
        let detail = try source("UI/ProviderDetail/ProviderDetailView.swift")
        let start = try XCTUnwrap(detail.range(of: "    private var nonInfoWarnings:"))
        let end = try XCTUnwrap(detail.range(of: "    private var statsFlow:"))
        // Opacity preserves layout; subtracting the hidden render isolates only the
        // warning's ink, wherever it moves. The count and Hide label cannot satisfy it.
        let disclosure = String(detail[start.lowerBound..<end.lowerBound])
            .replacingOccurrences(of: "Text(Self.boundedWarningMessage(warning.message))",
                                  with: "Text(Self.boundedWarningMessage(warning.message))"
                                    + ".opacity(hidesMessage ? 0 : 1)")
            .replacingOccurrences(of: "Text(warningsExpanded ? \"Hide\" : \"Show\")",
                                  with: "Text(warningsExpanded ? \"Hide\" : \"Show\")"
                                    + ".padding(.vertical, tallLabel ? 50 : 0)")
        let code = try source("UI/Components/PadzyTheme.swift")
            + warningRenderScript.replacingOccurrences(of: "$DISCLOSURE", with: disclosure)
        return try runSwift(code).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 5, let top = Double(parts[1]), let pixels = Int(parts[2]) else { return nil }
            let leadingEdges = parts[0].split(separator: ",").compactMap { Double($0) }
            guard !leadingEdges.isEmpty else { return nil }
            return WarningMeasurement(leadingEdges: leadingEdges, top: top, pixels: pixels,
                                      tallLabel: parts[3] == "true", wrapped: parts[4] == "true")
        }
    }

    private var warningRenderScript: String {
        """
        struct ProviderWarning {
            enum Level { case info, warning }
            let level: Level = .warning
            let message: String
        }
        struct Snapshot { let warnings: [ProviderWarning] }
        struct WarningProbe: View {
            let snapshot: Snapshot
            let hidesMessage: Bool
            let tallLabel: Bool
            let reduceMotion = true
            @State private var warningsExpanded = true
            var body: some View { warningDisclosure }
        $DISCLOSURE
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for tallLabel in [false, true] {
                for wrapped in [false, true] {
                    let message = wrapped
                        ? "Grok Build CLI credentials were rejected. Sign in to the Grok Build CLI again. "
                            + "Open Grok Build and sign in to see usage."
                        : "Short warning."
                    func render(hidden: Bool) -> NSBitmapImageRep {
                        let host = NSHostingView(rootView: WarningProbe(
                            snapshot: Snapshot(warnings: [ProviderWarning(message: message)]),
                            hidesMessage: hidden, tallLabel: tallLabel)
                            .frame(width: 600, height: 300, alignment: .topLeading)
                            .background(PadzyTheme.ground))
                        host.appearance = NSAppearance(named: appearance)
                        let panel = NSPanel(contentRect: NSRect(x: -3000, y: -3000, width: 600, height: 300),
                                            styleMask: [.borderless, .nonactivatingPanel],
                                            backing: .buffered, defer: false)
                        panel.contentView = host
                        panel.orderBack(nil)
                        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                        host.layoutSubtreeIfNeeded()
                        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        panel.orderOut(nil)
                        return bitmap
                    }
                    let visible = render(hidden: false)
                    let hidden = render(hidden: true)
                    let scale = Double(visible.pixelsWide) / 600
                    var leadingEdges: [Int] = []
                    var top = visible.pixelsHigh
                    var pixels = 0
                    var previousRowHadInk = false
                    for y in 0..<visible.pixelsHigh {
                        var rowHasInk = false
                        for x in 0..<visible.pixelsWide {
                            let lhs = visible.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                            let rhs = hidden.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                            let difference = max(abs(lhs.redComponent - rhs.redComponent),
                                                 abs(lhs.greenComponent - rhs.greenComponent),
                                                 abs(lhs.blueComponent - rhs.blueComponent))
                            if difference > 0.2 {
                                if !rowHasInk && !previousRowHadInk { leadingEdges.append(x) }
                                let band = leadingEdges.count - 1
                                leadingEdges[band] = min(leadingEdges[band], x)
                                top = min(top, y)
                                pixels += 1
                                rowHasInk = true
                            }
                        }
                        previousRowHadInk = rowHasInk
                    }
                    let leading = leadingEdges.map { String(Double($0) / scale) }.joined(separator: ",")
                    print(leading, Double(top) / scale, pixels, tallLabel, wrapped)
                }
            }
        }
        """
    }
}

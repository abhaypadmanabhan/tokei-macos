import AppKit
import XCTest
@testable import AIUsageDashboardCore

/// Compile the production quota row and its real dependencies into an offscreen probe.
/// The protected project need not compile the full application into the Core test bundle.
final class PopoverPaceTests: XCTestCase {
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

    /// Keep the complete production declaration, including its body, rather than copying it.
    private func declaration(_ signature: String, in text: String) throws -> String {
        let start = try XCTUnwrap(text.range(of: signature))
        let open = try XCTUnwrap(text[start.lowerBound...].firstIndex(of: "{"))
        var depth = 0
        for index in text[open...].indices {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1 }
            if depth == 0 { return String(text[start.lowerBound...index]) }
        }
        throw NSError(domain: "Unclosed production declaration", code: 1)
    }

    private let probeMain = """
    @main private struct Probe {
        @MainActor static func main() throws {
            _ = NSApplication.shared
            let now = Date()
            let snapshots = DemoFixture.snapshots(now: now)
            let cursor = snapshots.first { $0.providerID == .cursor }!
            let model = DashboardViewModel(now: { now })
            model.snapshots = snapshots
            let row = ActualQuotaRow(viewModel: model, snapshot: cursor)
            let marks = row.marks()
            precondition(marks.count == 1, "real quota row must contain exactly one PaceMark")
            let pace = marks[0].pace!
            precondition(pace.state == .ahead && abs(pace.delta - 18) < 0.001)
            precondition(marks[0].style?.symbol == "arrow.up.right")
            precondition(marks[0].style?.font == .system(size: 12, weight: .semibold))
            precondition(marks[0].style?.ink == PadzyTheme.ink3)
            let image = ImageRenderer(content: row.frame(width: 252, height: 24)
                .padding(8).background(PadzyTheme.menuPanel).preferredColorScheme(.dark))
            image.scale = 2
            let cgImage = image.cgImage!
            precondition(cgImage.width > 0 && cgImage.height > 0)
            if let folder = ProcessInfo.processInfo.environment["TOKEI_OFFSCREEN_PROOF_DIR"] {
                let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])!
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("cursor-quota-row.png"))
            }
            print("PASS real Grok Build quota row renders with arrow.up.right, delta 18")
            // Compare the production view's drawing inputs, not independently rasterized PNGs.
            // SwiftUI/SF Symbols may rasterize identical marks differently offscreen.
            for (used, expected, symbol) in [
                (64.99, QuotaPace.State.behind, "arrow.down.right"),
                (65.0, .onPace, "equal"), (70.0, .onPace, "equal"),
                (75.0, .onPace, "equal"), (75.01, .ahead, "arrow.up.right"),
                (88.0, .ahead, "arrow.up.right")
            ] {
                func window(_ provider: ProviderID, duration: TimeInterval? = 30 * 86400) -> QuotaWindow {
                    QuotaWindow(providerID: provider, type: .monthly, used: used, limit: 100,
                        resetAt: now.addingTimeInterval(9 * 86400), confidence: .providerReported,
                        source: "test", windowDuration: duration)
                }
                let cursorPace = QuotaPace(window: window(.cursor), now: now)!
                let codexPace = QuotaPace(window: window(.codex), now: now)!
                precondition(cursorPace.state == expected && codexPace.state == expected)
                let cursorStyle = PaceMark(pace: cursorPace).style!
                let codexStyle = PaceMark(pace: codexPace).style!
                precondition(cursorStyle == codexStyle, "same direction, threshold, font and ink")
                precondition(cursorStyle.symbol == symbol)
                precondition(cursorStyle.font == .system(size: 12, weight: .semibold))
                precondition(cursorStyle.ink == PadzyTheme.ink3)
                precondition(QuotaPace(window: window(.cursor, duration: nil), now: now) == nil)
            }
            precondition(PaceMark(pace: nil).style == nil, "unknown pace draws no arrow")
            let store = UserDefaults.standard
            let previous = store.volatileDomain(forName: UserDefaults.argumentDomain)
            var arguments = previous
            arguments["TokeiDemoCursorPace"] = "missing-duration"
            store.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            model.snapshots = DemoFixture.snapshots(now: now)
            let missing = ActualQuotaRow(viewModel: model, snapshot: model.snapshot(for: .cursor)!)
            precondition(missing.marks().count == 1 && missing.marks()[0].pace == nil)
            precondition(missing.marks()[0].style == nil)
            if let folder = ProcessInfo.processInfo.environment["TOKEI_OFFSCREEN_PROOF_DIR"] {
                let image = ImageRenderer(content: missing.frame(width: 252, height: 24)
                    .padding(8).background(PadzyTheme.menuPanel).preferredColorScheme(.dark))
                image.scale = 2
                let data = NSBitmapImageRep(cgImage: image.cgImage!).representation(using: .png, properties: [:])!
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("cursor-no-pace-row.png"))
            }
            store.setVolatileDomain(previous, forName: UserDefaults.argumentDomain)
            model.snapshots = []
            precondition(row.marks().first?.pace == nil, "missing window must not become neutral pace")
            print("PASS provider parity at both thresholds; no duration or window gives nil")
        }
    }
    """

    func testCompactHeaderKeepsPaceInProviderRows() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        XCTAssertFalse(menu.contains("BurnStrip("))
        let header = try declaration("var compactStatusHeader:", in: menu)
        XCTAssertFalse(header.contains("PaceMark("))
    }

    func testRealQuotaRowKeepsCursorAheadMarkAndSharedStyleOffscreen() throws {
        let menu = try source("UI/MenuBar/MenuBarView.swift")
        let declarations = try [
            "enum ProviderRowLayout", "func quotaRow(",
            "func tightestUtil(", "func baseline(",
            "func quotaBarColor(", "func resetText("
        ].map { try declaration($0, in: menu) }.joined(separator: "\n")
        let production = try [
            "UI/Components/PadzyTheme.swift", "UI/Components/AgentTint.swift",
            "UI/Components/ProviderMetadata.swift", "UI/Components/ProviderIcon.swift",
            "UI/Components/SavedAgeCopy.swift", "UI/Components/PaceCopy.swift",
            "UI/Components/PaceViews.swift", "UI/Components/ProviderVisibility.swift",
            "UI/MenuBar/PopoverFreshness.swift", "App/DemoFixture.swift",
            "App/DemoFixture+Empty.swift", "App/DemoMorningProof.swift"
        ].map(source).joined(separator: "\n")
        let bar = try declaration("struct MenuQuotaBar", in: menu)
        let program = production + "\n" + bar + "\n" + """
        @MainActor
        private struct ActualQuotaRow: View {
            let viewModel: DashboardViewModel
            let snapshot: ProviderSnapshot
            let reduceMotion = true
            var freshness: PopoverFreshness { PopoverFreshness(viewModel: viewModel, now: Date(),
                lowPower: false, refreshingAfterUpdate: false, completedAt: nil) }
            let paceBaselines = DemoFixture.paceBaselines
            var body: some View { quotaRow(snapshot) }
            func marks() -> [PaceMark] { findMarks(quotaRow(snapshot)) }
            \(declarations)
        }
        private func findMarks(_ value: Any, depth: Int = 0) -> [PaceMark] {
            if let mark = value as? PaceMark { return [mark] }
            guard depth < 40 else { return [] }
            return Mirror(reflecting: value).children.flatMap { findMarks($0.value, depth: depth + 1) }
        }
        """ + "\n" + probeMain
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tokei-popover-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = folder.appendingPathComponent("Probe.swift")
        try program.write(to: main, atomically: true, encoding: .utf8)
        let products = Bundle(for: DashboardViewModel.self).bundleURL.deletingLastPathComponent()
        let executable = folder.appendingPathComponent("probe")
        try run(["/usr/bin/swiftc", "-parse-as-library", "-DDEBUG", "-F", products.path,
                 "-framework", "AIUsageDashboardCore", "-Xlinker", "-rpath", "-Xlinker", products.path,
                 main.path, "-o", executable.path], folder: folder)
        let output = try run([executable.path], folder: folder)
        XCTAssertTrue(output.contains("PASS real Grok Build quota row renders with arrow.up.right, delta 18"), output)
        XCTAssertTrue(output.contains("PASS provider parity at both thresholds"), output)
        print(output)
        let tokenRow = try declaration("func tokenRow(", in: menu)
        XCTAssertFalse(tokenRow.contains("PaceMark"), "Tokens mode intentionally has no provider pace marks")
    }

    @discardableResult
    private func run(_ arguments: [String], folder: URL) throws -> String {
        let output = folder.appendingPathComponent("output")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        process.waitUntilExit()
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertEqual(process.terminationStatus, 0, text)
        return text
    }
}

import XCTest
@testable import AIUsageDashboardCore

extension PopoverHeaderTests {
    func testHeroKeepsItsRenderedSizeThroughVisibleRefreshAndCompletion() throws {
        try assertHeroSize(states: ["fresh", "updating", "completed", "fresh"])
    }

    func testHeroKeepsItsRenderedSizeAfterSilentStaleRecoveryAndColdOpen() throws {
        try assertHeroSize(states: ["stale", "fresh", "cold"])
    }

    private func assertHeroSize(states: [String]) throws {
        let menu = try menuBarSource(at: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"))
        // Compile the actual production view, so this checks SwiftUI's rendered sizing rather
        // than a duplicated font policy or the presence of a particular modifier.
        let hero = try XCTUnwrap(menu.components(separatedBy: "    var hero: some View {").dropFirst().first?
            .components(separatedBy: "    // MARK: Summary").first)
        let helpers = try ["UI/Components/PadzyTheme.swift", "UI/Components/SavedAgeCopy.swift",
                           "UI/Components/ProviderVisibility.swift", "UI/MenuBar/PopoverFreshness.swift"].map {
            try String(contentsOf: app.appendingPathComponent($0), encoding: .utf8)
        }.joined(separator: "\n")
        let program = helpers + "\n" + Self.heroSizingProbe
            .replacingOccurrences(of: "/* PRODUCTION HERO */", with: hero)
        let output = try probe(program, arguments: states)
        let sizes = output.split(separator: "\n").filter { $0.hasPrefix("SIZE ") }.map {
            $0.split(separator: " ").dropFirst(2).compactMap { Double($0) }
        }
        XCTAssertEqual(sizes.count, states.count, output)
        let initial = try XCTUnwrap(sizes.first)
        XCTAssertEqual(initial.count, 2, output)
        for size in sizes {
            guard initial.count == 2, size.count == 2 else { return XCTFail(output) }
            XCTAssertEqual(size[0], initial[0], accuracy: 1, output)
            XCTAssertEqual(size[1], initial[1], accuracy: 1, output)
        }
        XCTAssertTrue(menu.contains(".mono(size: 30, weight: .semibold)"))
        print(output)
    }

    private static let heroSizingProbe = #"""
        private struct HeroProbe: View {
            struct Model {
                let todayIsUnknown = false
                let menuBarTodayTotal = 2_230_000
                let todayCacheReadPhrase = "62% cached"
                var isLoading: Bool
            }
            struct Upgrade { let isRefreshing = false }
            let viewModel: Model
            let cacheUpgrade = Upgrade()
            let reduceMotion = true
            let clock = Date(timeIntervalSince1970: 1_793_178_000)
            let dataAt: Date
            let refreshFeedback: PopoverRefreshFeedback
            var freshness: PopoverFreshness {
                let now = clock
                let model = DashboardViewModel(now: { now })
                model.lastSyncedAt = dataAt
                model.isLoading = viewModel.isLoading
                return PopoverFreshness(viewModel: model, now: now, lowPower: false,
                    refreshingAfterUpdate: cacheUpgrade.isRefreshing, completedAt: refreshFeedback.completedAt)
            }
            var numberInk: Color { PadzyTheme.ink }
            var body: some View { hero }
            var hero: some View {
        /* PRODUCTION HERO */
        }
        @main private enum Probe {
            @MainActor static func main() throws {
                _ = NSApplication.shared
                NSApp.appearance = NSAppearance(named: .darkAqua)
                let now = Date(timeIntervalSince1970: 1_793_178_000)
                var host = NSHostingView(rootView: AnyView(EmptyView()))
                host.frame = NSRect(x: 0, y: 0, width: 300, height: 90)
                // The popover can compress vertically on a short screen. Only current
                // number width may scale the headline; an age line may not compress it.
                for state in CommandLine.arguments.dropFirst() {
                    if state == "cold" {
                        host = NSHostingView(rootView: AnyView(EmptyView()))
                        host.frame = NSRect(x: 0, y: 0, width: 300, height: 90)
                    }
                    var feedback = PopoverRefreshFeedback()
                    if state == "completed" {
                        feedback.observe(updating: true, refreshingAfterUpdate: false, now: now)
                        feedback.observe(updating: false, refreshingAfterUpdate: false, now: now)
                    }
                    let view = HeroProbe(viewModel: .init(isLoading: state == "updating"),
                        dataAt: now.addingTimeInterval(state == "stale" ? -720 : 0), refreshFeedback: feedback)
                    let expectedLine: String? = switch state {
                    case "updating": "Updating…"
                    case "completed": "Updated just now"
                    case "stale": "Updated 12 min ago"
                    default: nil
                    }
                    precondition(view.freshness.line == expectedLine, "Age line must change with the rendered state")
                    host.rootView = AnyView(view.frame(width: 300, height: 90).background(PadzyTheme.menuPanel))
                    host.layoutSubtreeIfNeeded()
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    // Only the headline uses bright ink; captions are below this threshold.
                    // Measure actual glyph pixels, since OCR bounds vary with nearby captions.
                    var xs: [Int] = [], ys: [Int] = []
                    for y in 0..<bitmap.pixelsHigh {
                        for x in 0..<bitmap.pixelsWide {
                            let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                            if min(color.redComponent, color.greenComponent, color.blueComponent) > 0.8 {
                                xs.append(x); ys.append(y)
                            }
                        }
                    }
                    precondition(!xs.isEmpty, "The headline must render")
                    print("SIZE \(state) \(xs.max()! - xs.min()! + 1) \(ys.max()! - ys.min()! + 1)")
                }
            }
        }
        """#
}

extension PopoverHeaderTests {
    func testToggleFreshnessRendersEveryGlyphOfLongWording() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView+Providers.swift"),
                                encoding: .utf8)
        let label = try XCTUnwrap(source.components(separatedBy: "            Text(freshness.rowLabel)")
            .dropFirst().first?.components(separatedBy: "\n        }").first)
        let theme = try String(contentsOf: app.appendingPathComponent("UI/Components/PadzyTheme.swift"),
                               encoding: .utf8)
        let program = theme + "\n" + Self.freshnessSizingProbe
            .replacingOccurrences(of: "/* PRODUCTION LABEL */", with: label)
        let output = try probe(program)
        XCTAssertTrue(output.contains("PASS all long freshness wording renders in full"), output)
        print(output)
    }

    private static let freshnessSizingProbe = #"""
    private struct FreshnessLabelProbe: View {
        struct Freshness { let rowLabel: String; let isStale = true }
        let freshness: Freshness
        var body: some View {
            Text(freshness.rowLabel)
    /* PRODUCTION LABEL */
        }
    }
    @main private enum Probe {
        @MainActor static func main() throws {
            _ = NSApplication.shared
            NSApp.appearance = NSAppearance(named: .darkAqua)
            // The 300pt popover leaves about 120pt beside the segmented control.
            // Compare actual glyph coverage with an unconstrained two-line reference,
            // not accessibility text (which stays complete even when pixels truncate).
            func ink<V: View>(_ view: V) -> Double {
                let renderer = ImageRenderer(content: view.frame(width: 120, height: 80)
                    .background(PadzyTheme.menuPanel))
                renderer.scale = 2
                let image = renderer.cgImage!
                let bitmap = NSBitmapImageRep(cgImage: image)
                var coverage = 0.0
                let background = bitmap.colorAt(x: 0, y: 0)!.usingColorSpace(.deviceRGB)!
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                        coverage += abs(color.redComponent - background.redComponent)
                    }
                }
                return coverage
            }
            for label in ["Updated 58 min ago", "Updated 12 days ago", "Refreshing after update…"] {
                let actual = ink(FreshnessLabelProbe(freshness: .init(rowLabel: label)))
                let complete = ink(Text(label).font(.mono(size: 11.5))
                    .foregroundColor(PadzyTheme.staleInk).multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .trailing))
                precondition(complete > 0, "Reference text must render")
                let ratio = actual / complete
                print("COVERAGE \(label): \(ratio)")
                fflush(stdout)
                precondition(abs(ratio - 1) < 0.02, "Truncated freshness: \(label)")
            }
            print("PASS all long freshness wording renders in full")
        }
    }
    """#
}

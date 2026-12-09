import AppKit
import SwiftUI
import XCTest

/// WP-C AC 8: burn text meets 4.5:1, marks meet 3:1, and Burn keeps its named ink roles.
final class BurnContrastTests: XCTestCase {
    private static let burnDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIUsageDashboardApp/UI/Burn")

    /// WCAG 2 relative luminance of an sRGB colour.
    private func luminance(_ color: Color) -> Double {
        let ns = NSColor(color).usingColorSpace(.sRGB)!
        func channel(_ value: CGFloat) -> Double {
            let v = Double(value)
            return v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(ns.redComponent) + 0.7152 * channel(ns.greenComponent) + 0.0722 * channel(ns.blueComponent)
    }

    private func contrast(_ foreground: Color, on background: Color) -> Double {
        let (a, b) = (luminance(foreground), luminance(background))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Where burn text sits: the dashboard ground, the menu panel, the share sheet's panel, and
    /// the strip's hover fill.
    private let surfaces: [(String, Color)] = [
        ("ground", PadzyTheme.ground), ("menuPanel", PadzyTheme.menuPanel),
        ("panel", PadzyTheme.panel), ("hairline", PadzyTheme.hairline)
    ]

    func testBurnTextMeetsFourPointFiveToOne() {
        let text: [(String, Color)] = [
            ("ink", PadzyTheme.ink), ("ink2", PadzyTheme.ink2), ("caption", BurnTone.caption), ("warn", PadzyTheme.warn)
        ]
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            for (name, ink) in text {
                for (surfaceName, surface) in surfaces {
                    XCTAssertGreaterThanOrEqual(contrast(ink, on: surface), 4.5, "\(name) on \(surfaceName)")
                }
            }
        }
    }

    func testMarksMeetThreeToOne() {
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            for (surfaceName, surface) in surfaces {
                XCTAssertGreaterThanOrEqual(contrast(BurnTone.mark, on: surface), 3, "mark on \(surfaceName)")
                XCTAssertGreaterThanOrEqual(contrast(PadzyTheme.accent, on: surface), 3, "accent on \(surfaceName)")
            }
        }
    }

    /// #114 raises these shared tokens for readable text everywhere, including Burn.
    func testQuietInksNowMeetTheTextFloor() {
        XCTAssertGreaterThanOrEqual(contrast(PadzyTheme.ink4, on: PadzyTheme.ground), 4.5)
        XCTAssertGreaterThanOrEqual(contrast(PadzyTheme.ink5, on: PadzyTheme.ground), 4.5)
    }

    /// Read the actual tab colours: a palette-only assertion missed the inactive tabs.
    func testDashboardControlsMeetTextContrastInBothAppearances() throws {
        let uiDirectory = Self.burnDirectory.deletingLastPathComponent()
        let source = try String(
            contentsOf: uiDirectory.appendingPathComponent("Dashboard/DashboardTabBar.swift"), encoding: .utf8
        )
        let inks: [(String, Color)] = [
            ("ink", PadzyTheme.ink), ("ink2", PadzyTheme.ink2), ("ink3", PadzyTheme.ink3),
            ("ink4", PadzyTheme.ink4), ("ink5", PadzyTheme.ink5)
        ]
        let used = inks.filter { source.contains("PadzyTheme.\($0.0)") }
        XCTAssertFalse(used.isEmpty)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                for (token, color) in used {
                    let ratio = contrast(color, on: PadzyTheme.ground)
                    print("CONTRAST dashboard \(token) \(name.rawValue): \(ratio):1")
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(token), \(name.rawValue)")
                }
            }
        }
    }

    func testBurnViewsUseTheToneNotTheFaintInks() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.burnDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "BurnTone.swift" }
        XCTAssertGreaterThan(files.count, 5, "the scan must see the burn sources at \(Self.burnDirectory.path)")
        var hits: [String] = []
        for file in files {
            for (index, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
            where line.contains("PadzyTheme.ink4") || line.contains("PadzyTheme.ink5") {
                hits.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        XCTAssertEqual(hits, [], "use BurnTone.caption for text, BurnTone.mark for icons and bars")
    }
}

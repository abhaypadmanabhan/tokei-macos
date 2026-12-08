import AppKit
import SwiftUI
import XCTest

final class ThemeContrastTests: XCTestCase {
    func testReadableNeutralTokensMeetAAOnEverySurfaceInBothAppearances() {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                let inks: [(String, Color)] = [
                    ("ink", PadzyTheme.ink), ("ink2", PadzyTheme.ink2),
                    ("ink3", PadzyTheme.ink3), ("staleInk", PadzyTheme.staleInk),
                    ("ink4", PadzyTheme.ink4), ("ink5", PadzyTheme.ink5), ("muted", PadzyTheme.muted)
                ]
                let surfaces: [(String, Color)] = [
                    ("ground", PadzyTheme.ground), ("window", PadzyTheme.window),
                    ("surface", PadzyTheme.surface), ("panel", PadzyTheme.panel),
                    ("statusBar", PadzyTheme.statusBar), ("menuPanel", PadzyTheme.menuPanel),
                    ("hairline", PadzyTheme.hairline), ("border2", PadzyTheme.border2)
                ]
                for (token, ink) in inks {
                    for (surface, background) in surfaces {
                        let foreground = luminance(ink), backdrop = luminance(background)
                        let ratio = (max(foreground, backdrop) + 0.05) / (min(foreground, backdrop) + 0.05)
                        XCTAssertGreaterThanOrEqual(
                            ratio, 4.5, "\(token) on \(surface), \(appearance.rawValue): \(ratio):1"
                        )
                    }
                }
            }
        }
    }

    func testLightAndDarkSurfacesResolveIndependently() {
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            XCTAssertGreaterThan(luminance(PadzyTheme.ground), 0.8)
            XCTAssertLessThan(luminance(PadzyTheme.ink5), 0.12)
        }
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            XCTAssertLessThan(luminance(PadzyTheme.ground), 0.01)
            XCTAssertGreaterThan(luminance(PadzyTheme.ink5), 0.26)
        }
    }

    private func luminance(_ color: Color) -> Double {
        let rgb = NSColor(color).usingColorSpace(.sRGB)!
        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent)
            + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
}

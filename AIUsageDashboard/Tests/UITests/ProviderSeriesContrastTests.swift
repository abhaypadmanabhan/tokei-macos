import AppKit
import SwiftUI
import XCTest
import AIUsageDashboardCore

/// Stacked neighbours must remain distinguishable on the dark Dashboard surfaces.
final class ProviderSeriesContrastTests: XCTestCase {
    private func linearRGB(_ color: Color) -> SIMD3<Double> {
        let rgb = NSColor(color).usingColorSpace(.sRGB)!
        func channel(_ value: CGFloat) -> Double {
            let value = Double(value)
            return value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(rgb.redComponent), channel(rgb.greenComponent), channel(rgb.blueComponent))
    }

    /// OKLab's Cartesian coordinates from linear sRGB (D65).
    private func oklab(_ color: Color) -> SIMD3<Double> {
        let rgb = linearRGB(color)
        let (red, green, blue) = (rgb.x, rgb.y, rgb.z)
        let light = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        return SIMD3(
            0.2104542553 * light + 0.7936177850 * medium - 0.0040720468 * short,
            1.9779984951 * light - 2.4285922050 * medium + 0.4505937099 * short,
            0.0259040371 * light + 0.7827717662 * medium - 0.8086757660 * short
        )
    }

    func testAdjacentChartSeriesHaveDistinctPerceptualColors() {
        let providers = ProviderID.allCases
        for (first, second) in zip(providers, providers.dropFirst()) {
            let lhs = oklab(ProviderUsageChart.seriesColor(first))
            let rhs = oklab(ProviderUsageChart.seriesColor(second))
            let distance = sqrt(pow(lhs.x - rhs.x, 2) + pow(lhs.y - rhs.y, 2) + pow(lhs.z - rhs.z, 2))
            XCTAssertGreaterThanOrEqual(distance, 0.06, "\(first) / \(second): \(distance)")
        }
    }

    func testEveryChartSeriesMeetsThreeToOneOnDarkDashboardSurfaces() {
        func luminance(_ color: Color) -> Double {
            let rgb = linearRGB(color)
            let (red, green, blue) = (rgb.x, rgb.y, rgb.z)
            return 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            for provider in ProviderID.allCases {
                let foreground = luminance(ProviderUsageChart.seriesColor(provider))
                for (name, surface) in [("ground", PadzyTheme.ground), ("panel", PadzyTheme.panel)] {
                    let background = luminance(surface)
                    let ratio = (max(foreground, background) + 0.05) / (min(foreground, background) + 0.05)
                    XCTAssertGreaterThanOrEqual(ratio, 3, "\(provider) on \(name): \(ratio):1")
                }
            }
        }
    }
}

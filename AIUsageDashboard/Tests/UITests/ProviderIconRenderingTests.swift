import AppKit
import SwiftUI
import XCTest
import AIUsageDashboardCore

final class ProviderIconRenderingTests: XCTestCase {
    private let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIUsageDashboardApp")

    @MainActor
    func testCompactMarksMatchVectorReference() throws {
        let bundle = Bundle(for: Self.self)
        for scheme in [ColorScheme.light, .dark] {
            for provider in [ProviderID.claudeCode, .codex, .cline, .cursor, .antigravity, .opencode] {
                for size in [12.0, 16, 20, 40] {
                    guard case .asset(let name) = ProviderMetadata.iconSource(for: provider, size: size) else {
                        continue
                    }
                    let filename = scheme == .dark ? "dark.svg" : "light.svg"
                    let url = app.appendingPathComponent(
                        "Resources/Assets.xcassets/ProviderLogos/\(name).imageset/\(filename)"
                    )
                    let vector = try XCTUnwrap(NSImage(contentsOf: url))
                    for scale in [1.0, 2] {
                        let width = max(size, ProviderIcon.slotWidth)
                        let actual = try renderIcon(
                            ProviderIcon(provider: provider, size: size, bundle: bundle), scheme: scheme, scale: scale
                        )
                        let reference = try renderIcon(
                            Image(nsImage: vector).resizable().renderingMode(.original).scaledToFit()
                                .frame(width: provider == .opencode ? 16 : size,
                                       height: provider == .opencode ? 20 : size)
                                .frame(width: width, height: size), scheme: scheme, scale: scale * 8
                        )
                        let pixels = try luminance(actual)
                        let high = try luminance(reference)
                        let samples = pixels.indices.map { index in
                            let columnIndex = index % actual.width, rowIndex = index / actual.width
                            var sum = 0.0
                            for row in 0..<8 {
                                for column in 0..<8 {
                                    sum += high[(rowIndex * 8 + row) * reference.width + columnIndex * 8 + column]
                                }
                            }
                            return sum / 64
                        }
                        let error = sqrt(zip(pixels, samples).reduce(0.0) { $0 + pow($1.0 - $1.1, 2) }
                            / Double(pixels.count))
                        let label = "\(provider) \(size)pt \(scale)x \(scheme) RMSE=\(error)"
                        print(label)
                        if scale == 1 && ((provider == .cline && size <= 20) || (provider == .cursor && size == 16)) {
                            XCTAssertLessThan(error, 10, label)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
private func renderIcon(_ view: some View, scheme: ColorScheme, scale: CGFloat) throws -> CGImage {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
    renderer.scale = scale
    return try XCTUnwrap(renderer.cgImage)
}

private func luminance(_ image: CGImage) throws -> [Double] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = try XCTUnwrap(CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(CGColor(srgbRed: 0.075, green: 0.075, blue: 0.094, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (0..<image.width * image.height).map {
        0.2126 * Double(bytes[$0 * 4]) + 0.7152 * Double(bytes[$0 * 4 + 1]) + 0.0722 * Double(bytes[$0 * 4 + 2])
    }
}

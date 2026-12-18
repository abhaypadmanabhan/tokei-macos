import AppKit
import XCTest

final class WidgetRenderTests: XCTestCase {
    func testEveryProofStateRendersInBothFamiliesAndAppearances() throws {
        let renders = try WidgetRenderHarness.renderProofStates()
        let images = renders.images
        XCTAssertEqual(images.count, 16)
        XCTAssertEqual(images["live-medium-light.png"], renders.environmentRenders["medium"],
                       "the explicit family must preserve the environment-driven view")
        XCTAssertNotEqual(images["live-small-light.png"], renders.environmentRenders["small"],
                          "small must take its own layout branch, not squeeze the default medium view")
        let output = ProcessInfo.processInfo.environment["TOKEI_RENDER_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        if let output { try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true) }

        for state in ["live", "stale", "failure", "empty"] {
            for (family, width) in [("small", 328), ("medium", 688)] {
                var appearances: [Data] = []
                for appearance in ["light", "dark"] {
                    let name = "\(state)-\(family)-\(appearance).png"
                    guard let png = images[name] else {
                        XCTFail("Missing render: \(name)")
                        continue
                    }
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png), name)
                    XCTAssertEqual(bitmap.pixelsWide, width, name)
                    XCTAssertEqual(bitmap.pixelsHigh, 328, name)
                    let pixels = try XCTUnwrap(bitmap.bitmapData, name)
                    let bytes = Data(bytes: pixels, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
                    // A PNG header or a solid widget background is not rendered content.
                    var colors = Set<UInt32>()
                    for row in 0..<bitmap.pixelsHigh {
                        for column in 0..<bitmap.pixelsWide {
                            let offset = row * bitmap.bytesPerRow + column * bitmap.samplesPerPixel
                            colors.insert(UInt32(pixels[offset]) << 16
                                | UInt32(pixels[offset + 1]) << 8 | UInt32(pixels[offset + 2]))
                        }
                    }
                    XCTAssertGreaterThan(colors.count, 8, "\(name) is blank or has no visible content")
                    appearances.append(bytes)
                    if let output { try png.write(to: output.appendingPathComponent(name), options: .atomic) }
                }
                if appearances.count == 2 {
                    XCTAssertNotEqual(appearances[0], appearances[1], "\(state)-\(family) ignores the color scheme")
                }
            }
        }
    }
}

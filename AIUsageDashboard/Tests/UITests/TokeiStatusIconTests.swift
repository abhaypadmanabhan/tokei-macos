import AppKit
import XCTest

final class TokeiStatusIconTests: XCTestCase {
    func testWasteKeepsUsageAccentAndCutsNotch() throws {
        for percent in [88.0, 100.0] {
            let image = TokeiStatusIcon.image(percent: percent, hasWaste: true)
            XCTAssertFalse(image.isTemplate, "Usage at \(percent)% must retain colour")
            for scale in [1, 2] {
                let bitmap = try rasterize(image, scale: scale)
                let accent = try pixel(bitmap, column: 5, row: 3, scale: scale)
                XCTAssertEqual(accent.alphaComponent, 1, accuracy: 0.01)
                // Brand pink (#FF3B70), sampled inside the fill, away from antialiasing.
                XCTAssertEqual(accent.redComponent, 1, accuracy: 0.02)
                XCTAssertEqual(accent.greenComponent, 59.0 / 255, accuracy: 0.02)
                XCTAssertEqual(accent.blueComponent, 112.0 / 255, accuracy: 0.02)
                try assertNotch(percent: percent, scale: scale, waste: bitmap)
            }
        }
    }

    func testIdleWasteRemainsTemplateWithNotch() throws {
        for percent: Double? in [nil, 0] {
            let image = TokeiStatusIcon.image(percent: percent, hasWaste: true)
            XCTAssertTrue(image.isTemplate)
            for scale in [1, 2] {
                let bitmap = try rasterize(image, scale: scale)
                let ink = try pixel(bitmap, column: 5, row: 3, scale: scale)
                XCTAssertEqual(ink.alphaComponent, 1, accuracy: 0.01)
                XCTAssertEqual(ink.redComponent, 0, accuracy: 0.01)
                XCTAssertEqual(ink.greenComponent, 0, accuracy: 0.01)
                XCTAssertEqual(ink.blueComponent, 0, accuracy: 0.01)
                try assertNotch(percent: percent, scale: scale, waste: bitmap)
            }
        }
    }

    private func assertNotch(percent: Double?, scale: Int, waste: NSBitmapImageRep) throws {
        // This pixel is inside the original upper-right corner and the circular cut.
        // Compare with the unmarked image so an already-transparent corner cannot pass.
        let plainImage = TokeiStatusIcon.image(percent: percent)
        XCTAssertEqual(plainImage.isTemplate, percent == nil || percent == 0)
        let plain = try rasterize(plainImage, scale: scale)
        XCTAssertGreaterThan(try pixel(plain, column: 15, row: 2, scale: scale).alphaComponent, 0.9)
        XCTAssertEqual(try pixel(waste, column: 15, row: 2, scale: scale).alphaComponent, 0, accuracy: 0.01)
    }

    private func rasterize(_ image: NSImage, scale: Int) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 18 * scale, pixelsHigh: 18 * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = image.size
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private func pixel(_ bitmap: NSBitmapImageRep, column: Int, row: Int, scale: Int) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: column * scale + scale / 2, y: row * scale + scale / 2)?.usingColorSpace(.sRGB))
    }
}

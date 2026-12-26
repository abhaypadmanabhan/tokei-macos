import AppKit
import Foundation
import SwiftUI
import XCTest
import AIUsageDashboardCore

final class ProviderIconTests: XCTestCase {
    private let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIUsageDashboardApp")

    func testEveryProviderHasADistinctOfficialMarkSymbolOrMonogram() {
        XCTAssertEqual(ProviderID.allCases.count, 9)
        let assets: [ProviderID: String] = [
            .claudeCode: "provider_claude", .codex: "provider_openai", .cursor: "provider_cursor",
            .cline: "provider_cline", .antigravity: "provider_antigravity"
        ]
        let monograms: [ProviderID: String] = [
            .copilot: "Cp", .grok: "Gk", .opencode: "Oc"
        ]
        XCTAssertEqual(Set(monograms.values).count, monograms.count)
        var identifiers = Set<String>()
        for provider in ProviderID.allCases {
            let name = ProviderMetadata.iconName(for: provider)
            XCTAssertFalse(name.isEmpty)
            switch ProviderMetadata.iconSource(for: provider, size: 16) {
            case .asset(let name):
                XCTAssertEqual(name, assets[provider])
                XCTAssertTrue(identifiers.insert(name).inserted)
            case .monogram(let monogram):
                XCTAssertEqual(monogram, monograms[provider])
                XCTAssertTrue(identifiers.insert(monogram).inserted, "Duplicate identity for \(provider)")
            default:
                // Keep the test compilable on dev, where the symbol case does not exist yet.
                XCTAssertEqual(provider, .gemini)
                XCTAssertEqual(
                    String(describing: ProviderMetadata.iconSource(for: provider, size: 16)), "symbol(\"sparkle\")"
                )
                XCTAssertTrue(identifiers.insert("sparkle").inserted)
            }
        }
        XCTAssertEqual(ProviderMetadata.iconSource(for: .codex, size: 16), .asset("provider_openai"))
        XCTAssertEqual(identifiers.count, 9)
    }

    func testOfficialLogosRenderAtSettingsAndAgentsSizes() throws {
        for provider in [ProviderID.claudeCode, .codex, .cursor, .cline] {
            for size in [16.0, 20.0] {
                guard case .asset(let name) = ProviderMetadata.iconSource(for: provider, size: size) else {
                    XCTFail("\(provider) must use official artwork at \(size)pt")
                    continue
                }
                let folder = app.appendingPathComponent("Resources/Assets.xcassets/ProviderLogos/\(name).imageset")
                let data = try Data(contentsOf: folder.appendingPathComponent("Contents.json"))
                let contents = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let properties = try XCTUnwrap(contents["properties"] as? [String: Any])
                XCTAssertEqual(properties["preserves-vector-representation"] as? Bool, true)
                let images = try XCTUnwrap(contents["images"] as? [[String: Any]])
                XCTAssertFalse(images.isEmpty)
                for image in images {
                    let filename = try XCTUnwrap(image["filename"] as? String)
                    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(filename).path))
                }
            }
        }
    }

    func testOpenAIDrawnMarkFillsCompactSlots() throws {
        let image = try XCTUnwrap(Bundle(for: Self.self).image(forResource: "provider_openai"))
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let theme = try XCTUnwrap(NSAppearance(named: appearance))
            for size in [16, 20] {
                let pixels = size * 2
                let bitmap = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                let rect = NSRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels))
                theme.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    context.cgContext.clear(rect)
                    image.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
                    NSGraphicsContext.restoreGraphicsState()
                }
                var columns = Set<Int>()
                var rows = Set<Int>()
                for column in 0..<pixels {
                    for row in 0..<pixels where (bitmap.colorAt(x: column, y: row)?.alphaComponent ?? 0) > 0.1 {
                        columns.insert(column)
                        rows.insert(row)
                    }
                }
                let width = (columns.max() ?? -1) - (columns.min() ?? 0) + 1
                let height = (rows.max() ?? -1) - (rows.min() ?? 0) + 1
                XCTAssertGreaterThanOrEqual(Double(width) / Double(pixels), 0.75, "\(appearance), \(size)pt")
                XCTAssertGreaterThanOrEqual(Double(height) / Double(pixels), 0.75, "\(appearance), \(size)pt")
            }
        }
    }

    func testAntigravityUsesOfficialRenderedMarkAtEverySize() {
        for size in [12.0, 16, 20, 40] {
            XCTAssertEqual(ProviderMetadata.iconSource(for: .antigravity, size: size), .asset("provider_antigravity"))
        }
    }

    func testAgentsAndLiveQuotaUseOriginalProviderIcons() throws {
        let agents = try String(
            contentsOf: app.appendingPathComponent("UI/Connections/ConnectionRow.swift"), encoding: .utf8
        )
        XCTAssertFalse(agents.contains("ProviderBrandMark"))
        XCTAssertFalse(agents.contains("if providerID == .gemini"))
        XCTAssertTrue(agents.contains("ProviderIcon(provider: providerID, size: 20)"))
        XCTAssertTrue(agents.contains(".frame(width: 28, height: 28)"))
        let quota = try String(
            contentsOf: app.appendingPathComponent("UI/Settings/ClaudeStatusLineRow.swift"), encoding: .utf8
        )
        XCTAssertTrue(quota.contains("ProviderIcon(provider: .claudeCode, size: 16)"))
        XCTAssertFalse(quota.contains("ProviderBrandMark"))
    }

    func testEveryMonogramFitsEveryRenderedSlotAtTheProductionFont() throws {
        let source = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderIcon.swift"), encoding: .utf8
        )
        // Read the actual renderer's font and frame, including the old proportional
        // layout, so a regression fails on measured glyph width rather than compilation.
        let fixedFont = try scalar(named: "monogramFontSize", in: source)
        let fixedSlot = try scalar(named: "slotWidth", in: source)
        let usesFixedFont = source.contains(".system(size: Self.monogramFontSize, weight: .semibold)")
        let usesSharedSlot = source.contains(".frame(width: max(size, Self.slotWidth), height: size)")
        if !usesFixedFont {
            XCTAssertTrue(source.contains(".system(size: size * 0.8, weight: .semibold)"))
        }
        if !usesSharedSlot {
            XCTAssertTrue(source.contains(".frame(width: size, height: size)"))
        }
        // Quota adds an outer slot; all Tokens, Settings and compact Route sites use 16pt.
        for (site, size, outerSlot) in [
            ("Quota", 12.0, 18.0), ("Tokens/Settings/Route", 16.0, 16.0), ("Agents", 20.0, 28.0)
        ] {
            let fontSize = usesFixedFont ? try XCTUnwrap(fixedFont) : size * 0.8
            XCTAssertEqual(fontSize, 10, "Design GO: fixed 10pt on every compact surface")
            let slot = usesSharedSlot ? max(size, try XCTUnwrap(fixedSlot)) : outerSlot
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            for provider in ProviderID.allCases.map(Optional.some) + [nil] {
                guard case .monogram(let text) = ProviderMetadata.iconSource(for: provider, size: size) else {
                    continue
                }
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(
                    width, slot, "\(site): \(text) at \(fontSize)pt is \(width)pt wide in \(slot)pt"
                )
            }
        }
    }

    func testMonogramSizingAndUniformSlotHaveOneSharedDefinition() throws {
        let icon = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderIcon.swift"), encoding: .utf8
        )
        XCTAssertEqual(try scalar(named: "monogramFontSize", in: icon), 10)
        XCTAssertEqual(try scalar(named: "slotWidth", in: icon), 18)
        let menu = try menuBarSource(at: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"))
        XCTAssertTrue(menu.contains("static let quotaSlotWidth = ProviderIcon.slotWidth"))
        XCTAssertTrue(menu.contains("static let tokenGap: CGFloat = 9"))
        XCTAssertFalse(
            menu.contains("width: agentMetric == .quota"), "An outer narrow frame must not undo the uniform slot"
        )
        let metadata = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderMetadata.swift"), encoding: .utf8
        )
        XCTAssertTrue(metadata.contains("private static let monograms: [ProviderID: String]"))
    }

    func testUnknownProviderHasAFallbackAndSpokenName() {
        let unknown = ProviderID(rawValue: "future_provider")
        XCTAssertEqual(ProviderMetadata.iconSource(for: unknown, size: 12), .monogram("?"))
        XCTAssertEqual(ProviderMetadata.iconName(for: unknown), "Unknown provider")
    }

    func testOpenCodeMinimumSizeAndClearSpaceAreRespected() {
        for size in [12.0, 16, 20] {
            XCTAssertEqual(ProviderMetadata.iconSource(for: .opencode, size: size), .monogram("Oc"))
        }
        XCTAssertEqual(ProviderMetadata.iconSource(for: .opencode, size: 40), .asset("provider_opencode"))
    }

    func testOfficialAssetsKeepVectorsAndBothOriginalAppearances() throws {
        for name in [
            "provider_openai", "provider_opencode", "provider_claude", "provider_cursor",
            "provider_antigravity", "provider_cline"
        ] {
            let folder = app.appendingPathComponent("Resources/Assets.xcassets/ProviderLogos/\(name).imageset")
            let data = try Data(contentsOf: folder.appendingPathComponent("Contents.json"))
            let contents = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let properties = try XCTUnwrap(contents["properties"] as? [String: Any])
            XCTAssertEqual(properties["preserves-vector-representation"] as? Bool, true)
            XCTAssertEqual(properties["template-rendering-intent"] as? String, "original")
            let images = try XCTUnwrap(contents["images"] as? [[String: Any]])
            XCTAssertEqual(images.count, 2)
            for image in images {
                let filename = try XCTUnwrap(image["filename"] as? String)
                XCTAssertEqual(URL(fileURLWithPath: filename).pathExtension, "svg")
                XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(filename).path))
            }
            let dark = try XCTUnwrap(images.last?["appearances"] as? [[String: String]])
            XCTAssertEqual(dark, [["appearance": "luminosity", "value": "dark"]])
        }
    }

}

extension ProviderIconTests {
    /// No snapshot-layout harness exists; pin the production row's unconditional
    /// fixed slot and gap, then check actual bar alignment in the app captures.
    func testQuotaRowsReserveUniformLogoSlotAndEightPointGap() throws {
        let source = try menuBarSource(at: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"))
        let start = try XCTUnwrap(source.range(of: "func quotaRow(_ snapshot:"))
        let end = try XCTUnwrap(source.range(
            of: "func quotaCaption", range: start.upperBound..<source.endIndex
        ))
        let row = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(row.contains("HStack(spacing: ProviderRowLayout.quotaGap)"))
        XCTAssertTrue(row.contains(
            "ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.quotaIconSize)"
        ))
        XCTAssertTrue(row.contains(".frame(width: ProviderRowLayout.quotaSlotWidth)"))
        XCTAssertFalse(row.contains("ProviderBrandMark"))
        XCTAssertTrue(row.contains(".frame(minHeight: ProviderRowLayout.minHeight)"))
        let nameStart = try XCTUnwrap(row.range(of: "Text(snapshot.displayName)"))
        let nameEnd = try XCTUnwrap(row.range(of: "MenuQuotaBar(", range: nameStart.upperBound..<row.endIndex))
        let name = row[nameStart.upperBound..<nameEnd.lowerBound]
        XCTAssertTrue(name.contains(".frame(width: 76, alignment: .leading)"), "TOK-530 fixes the name column at 76 pt")
        XCTAssertTrue(name.contains(".lineLimit(1)"))
        XCTAssertTrue(name.contains(".truncationMode(.tail)"))
        let icon = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderIcon.swift"), encoding: .utf8
        )
        XCTAssertTrue(icon.contains(".frame(width: max(size, Self.slotWidth), height: size)"))
        XCTAssertTrue(icon.contains(".accessibilityLabel(ProviderMetadata.iconName(for: provider))"))
        XCTAssertFalse(icon.contains(".template"))
        XCTAssertTrue(icon.contains("switch ProviderMetadata.iconSource(for: provider, size: size)"))
        XCTAssertTrue(icon.contains("case .monogram(let monogram):\n                monogramView(monogram)"))
        XCTAssertTrue(icon.contains("Text(monogram)"), "Render the selected identity, not the display-name initial")
        XCTAssertFalse(icon.contains("prefix(1)"))
    }

    func testEveryProviderRowKeepsItsMinimumHeightIncludingFailures() throws {
        let source = try menuBarSource(at: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"))
        for (startName, endName) in [
            ("func tokenRow(", "func quotaRow("),
            ("func quotaRow(", "func quotaCaption("),
            ("func nameOnlyRow(", "func statusRow(")
        ] {
            let start = try XCTUnwrap(source.range(of: startName))
            let end = try XCTUnwrap(source.range(of: endName, range: start.upperBound..<source.endIndex))
            XCTAssertTrue(source[start.lowerBound..<end.lowerBound].contains(
                ".frame(minHeight: ProviderRowLayout.minHeight)"
            ), "\(startName) must retain 18pt in Tokens and Quota, including failing rows")
        }
        let failingStart = try XCTUnwrap(source.range(of: "var failingRows:"))
        let failingEnd = try XCTUnwrap(source.range(of: "func tokenRow("))
        let failing = source[failingStart.lowerBound..<failingEnd.lowerBound]
        XCTAssertTrue(failing.contains("statusRow(status, provider: snapshot)"))
        XCTAssertTrue(source.contains("static let minHeight: CGFloat = 18"))
    }

    func testCaptionsAndStatusesUseTheSameSlotsAndGapsAsRows() throws {
        let source = try menuBarSource(at: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"))
        XCTAssertTrue(source.contains("static let quotaIconSize: CGFloat = 12"))
        XCTAssertTrue(source.contains("static let quotaSlotWidth = ProviderIcon.slotWidth"))
        XCTAssertTrue(source.contains("static let quotaGap = PadzySpace.s"))
        XCTAssertTrue(source.contains("static let tokenIconSize: CGFloat = 16"))
        XCTAssertTrue(source.contains("static let tokenGap: CGFloat = 9"))
        XCTAssertTrue(source.contains("HStack(spacing: ProviderRowLayout.quotaGap)"))
        XCTAssertTrue(source.contains("HStack(spacing: ProviderRowLayout.tokenGap)"))
        XCTAssertEqual(source.components(separatedBy: ".padding(.leading, providerContentInset)").count - 1, 0)
        XCTAssertFalse(source.contains(".padding(.leading, 27)"))
    }
}

extension ProviderIconTests {
    func testEveryProviderMarkResolvesThroughProviderIcon() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: app, includingPropertiesForKeys: nil
        ))
        var checkedFiles = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(source.contains("ProviderBrandMark"), file.path)
            XCTAssertFalse(source.contains("ProviderMark("), file.path)
            checkedFiles += 1
        }
        XCTAssertGreaterThan(checkedFiles, 0)
        let route = try String(
            contentsOf: app.appendingPathComponent("UI/Components/RouteNextView.swift"), encoding: .utf8
        )
        XCTAssertTrue(route.contains("ProviderIcon(provider: target"))
        XCTAssertFalse(route.contains(".tinted("))
        for size in [16.0, 20, 28] {
            let source = ProviderMetadata.iconSource(for: .gemini, size: size)
            XCTAssertNotEqual(source, .monogram("Gm"))
            XCTAssertEqual(String(describing: source), "symbol(\"sparkle\")")
        }
    }
}

private func scalar(named name: String, in source: String) throws -> CGFloat? {
    let pattern = "static let " + name + ": CGFloat = ([0-9.]+)"
    let regex = try NSRegularExpression(pattern: pattern)
    guard let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
          let range = Range(match.range(at: 1), in: source),
          let value = Double(source[range]) else { return nil }
    return CGFloat(value)
}

extension ProviderIconTests {
    func testObsoleteProviderAssetsAreNotShipped() throws {
        let legacy = app.appendingPathComponent("Resources/Assets.xcassets/ProviderMarks")
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
        let features = app.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/FEATURES.md")
        let description = try String(contentsOf: features, encoding: .utf8)
        XCTAssertFalse(description.contains("Antigravity uses Ag"))
    }

    func testOfficialLogosHaveVisibleInkInLightAppearance() throws {
        let appearance = try XCTUnwrap(NSAppearance(named: .aqua))
        for provider in ProviderID.allCases {
            for size in [12, 16, 20, 28] {
                guard case .asset(let name) = ProviderMetadata.iconSource(for: provider, size: Double(size)) else {
                    continue
                }
                let image = try XCTUnwrap(Bundle(for: Self.self).image(forResource: name))
                let pixels = size * 2
                let bitmap = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                let rect = NSRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels))
                appearance.performAsCurrentDrawingAppearance {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    NSColor.white.setFill()
                    rect.fill()
                    image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
                    NSGraphicsContext.restoreGraphicsState()
                }
                var visiblePixels = 0
                for column in 0..<pixels {
                    for row in 0..<pixels {
                        let color = try XCTUnwrap(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB))
                        if min(color.redComponent, color.greenComponent, color.blueComponent) < 0.7 {
                            visiblePixels += 1
                        }
                    }
                }
                // Catch missing/white artwork; screen captures still verify each actual surface.
                XCTAssertGreaterThan(Double(visiblePixels) / Double(pixels * pixels), 0.05, "\(name), \(size)pt")
            }
        }
    }
}


extension ProviderIconTests {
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
                            let x = index % actual.width, y = index / actual.width
                            var sum = 0.0
                            for row in 0..<8 {
                                for column in 0..<8 {
                                    sum += high[(y * 8 + row) * reference.width + x * 8 + column]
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

import Foundation
import XCTest
import AIUsageDashboardCore

final class ProviderIconTests: XCTestCase {
    private let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIUsageDashboardApp")

    func testEveryProviderHasADistinctOfficialMarkOrMonogram() {
        XCTAssertEqual(ProviderID.allCases.count, 9)
        let monograms: [ProviderID: String] = [
            .claudeCode: "Cl", .cursor: "Cu", .cline: "Cn", .copilot: "Cp",
            .gemini: "Gm", .grok: "Gk", .antigravity: "Ag", .opencode: "Oc"
        ]
        XCTAssertEqual(Set(monograms.values).count, 8)
        var identifiers = Set<String>()
        for provider in ProviderID.allCases {
            let name = ProviderMetadata.iconName(for: provider)
            XCTAssertFalse(name.isEmpty)
            switch ProviderMetadata.iconSource(for: provider, size: 16) {
            case .asset(let name):
                XCTAssertEqual(provider, .codex)
                XCTAssertTrue(identifiers.insert(name).inserted)
            case .monogram(let monogram):
                XCTAssertEqual(monogram, monograms[provider])
                XCTAssertTrue(identifiers.insert(monogram).inserted, "Duplicate identity for \(provider)")
            }
        }
        XCTAssertEqual(ProviderMetadata.iconSource(for: .codex, size: 16), .asset("provider_openai"))
        XCTAssertEqual(identifiers.count, 9)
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
        for name in ["provider_openai", "provider_opencode"] {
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

    /// No snapshot-layout harness exists; pin the production row's unconditional
    /// fixed slot and gap, then check actual bar alignment in the app captures.
    func testQuotaRowsReserveUniformLogoSlotAndEightPointGap() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private func quotaRow(_ snapshot:"))
        let end = try XCTUnwrap(source.range(
            of: "private func quotaCaption", range: start.upperBound..<source.endIndex
        ))
        let row = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(row.contains("HStack(spacing: ProviderRowLayout.quotaGap)"))
        XCTAssertTrue(row.contains(
            "ProviderIcon(provider: snapshot.providerID, size: ProviderRowLayout.quotaIconSize)"
        ))
        XCTAssertTrue(row.contains(".frame(width: ProviderRowLayout.quotaSlotWidth)"))
        XCTAssertFalse(row.contains("ProviderBrandMark"))
        XCTAssertTrue(row.contains(".frame(minHeight: ProviderRowLayout.minHeight)"))
        XCTAssertFalse(row.contains("Text(snapshot.displayName)"))
        let icon = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderIcon.swift"), encoding: .utf8
        )
        XCTAssertTrue(icon.contains(".frame(width: size, height: size)"))
        XCTAssertTrue(icon.contains(".accessibilityLabel(ProviderMetadata.iconName(for: provider))"))
        XCTAssertFalse(icon.contains(".template"))
        XCTAssertTrue(icon.contains("switch ProviderMetadata.iconSource(for: provider, size: size)"))
        XCTAssertTrue(icon.contains("case .monogram(let monogram):\n                monogramView(monogram)"))
        XCTAssertTrue(icon.contains("Text(monogram)"), "Render the selected identity, not the display-name initial")
        XCTAssertFalse(icon.contains("prefix(1)"))
    }

    func testEveryProviderRowKeepsItsMinimumHeightIncludingFailures() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        for (startName, endName) in [
            ("private func tokenRow(", "private func quotaRow("),
            ("private func quotaRow(", "private func quotaCaption("),
            ("private func nameOnlyRow(", "private func statusRow(")
        ] {
            let start = try XCTUnwrap(source.range(of: startName))
            let end = try XCTUnwrap(source.range(of: endName, range: start.upperBound..<source.endIndex))
            XCTAssertTrue(source[start.lowerBound..<end.lowerBound].contains(
                ".frame(minHeight: ProviderRowLayout.minHeight)"
            ), "\(startName) must retain 18pt in Tokens and Quota, including failing rows")
        }
        let failingStart = try XCTUnwrap(source.range(of: "private var failingRows:"))
        let failingEnd = try XCTUnwrap(source.range(of: "private func tokenRow("))
        XCTAssertTrue(source[failingStart.lowerBound..<failingEnd.lowerBound].contains("nameOnlyRow(snapshot)"))
        XCTAssertTrue(source.contains("static let minHeight: CGFloat = 18"))
    }

    func testCaptionsAndStatusesUseTheSameSlotsAndGapsAsRows() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("static let quotaIconSize: CGFloat = 12"))
        XCTAssertTrue(source.contains("static let quotaSlotWidth: CGFloat = 18"))
        XCTAssertTrue(source.contains("static let quotaGap = PadzySpace.s"))
        XCTAssertTrue(source.contains("static let tokenIconSize: CGFloat = 16"))
        XCTAssertTrue(source.contains("static let tokenGap: CGFloat = 9"))
        XCTAssertTrue(source.contains("ProviderRowLayout.quotaSlotWidth + ProviderRowLayout.quotaGap"))
        XCTAssertTrue(source.contains("ProviderRowLayout.tokenIconSize + ProviderRowLayout.tokenGap"))
        XCTAssertEqual(source.components(separatedBy: ".padding(.leading, providerContentInset)").count - 1, 3)
        XCTAssertFalse(source.contains(".padding(.leading, 27)"))
    }
}

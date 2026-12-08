import Foundation
import XCTest
import AIUsageDashboardCore

final class ProviderIconTests: XCTestCase {
    private let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("AIUsageDashboardApp")

    func testEveryProviderHasAnOfficialMarkOrItsInitial() {
        XCTAssertEqual(ProviderID.allCases.count, 9)
        for provider in ProviderID.allCases {
            let name = ProviderMetadata.iconName(for: provider)
            XCTAssertFalse(name.isEmpty)
            switch ProviderMetadata.iconSource(for: provider, size: 16) {
            case .asset(let name): XCTAssertFalse(name.isEmpty)
            case .monogram(let letter): XCTAssertEqual(letter, String(name.prefix(1)))
            }
        }
        XCTAssertEqual(ProviderMetadata.iconSource(for: .codex, size: 16), .asset("provider_openai"))
        XCTAssertEqual(ProviderMetadata.iconSource(for: .gemini, size: 16), .monogram("G"))
        XCTAssertEqual(ProviderMetadata.iconSource(for: .claudeCode, size: 16), .monogram("C"))
    }

    func testUnknownProviderHasAFallbackAndSpokenName() {
        let unknown = ProviderID(rawValue: "future_provider")
        XCTAssertEqual(ProviderMetadata.iconSource(for: unknown, size: 12), .monogram("?"))
        XCTAssertEqual(ProviderMetadata.iconName(for: unknown), "Unknown provider")
    }

    func testOpenCodeMinimumSizeAndClearSpaceAreRespected() {
        for size in [12.0, 16, 20] {
            XCTAssertEqual(ProviderMetadata.iconSource(for: .opencode, size: size), .monogram("O"))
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
    func testQuotaRowsReserveTwelvePointLogoSlotAndEightPointGap() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/MenuBar/MenuBarView.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private func quotaRow(_ snapshot:"))
        let end = try XCTUnwrap(source.range(
            of: "private func quotaCaption", range: start.upperBound..<source.endIndex
        ))
        let row = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(row.contains("HStack(spacing: PadzySpace.s)"))
        XCTAssertTrue(row.contains("ProviderIcon(provider: snapshot.providerID, size: 12)"))
        XCTAssertFalse(row.contains("ProviderBrandMark"))
        XCTAssertTrue(row.contains(".frame(minHeight: 18)"), "Smaller artwork must retain the existing row height")
        XCTAssertFalse(row.contains("Text(snapshot.displayName)"))
        let icon = try String(
            contentsOf: app.appendingPathComponent("UI/Components/ProviderIcon.swift"), encoding: .utf8
        )
        XCTAssertTrue(icon.contains(".frame(width: size, height: size)"))
        XCTAssertTrue(icon.contains(".accessibilityLabel(ProviderMetadata.iconName(for: provider))"))
        XCTAssertFalse(icon.contains(".template"))
    }
}

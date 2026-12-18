import Foundation

/// Like the Release-exclusion test, compile the real shared sources without changing target membership.
enum WidgetRenderHarness {
    struct Renders: Decodable {
        let images: [String: Data]
        let environmentRenders: [String: Data]
    }

    static func renderProofStates() throws -> Renders {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let main = directory.appendingPathComponent("WidgetRenderMain.swift")
        try program.write(to: main, atomically: true, encoding: .utf8)
        let executable = directory.appendingPathComponent("widget-render")
        let sources = [
            "AIUsageDashboardApp/Core/Widget/WidgetSnapshot.swift",
            "AIUsageDashboardApp/UI/Components/PadzyTheme.swift",
            "AIUsageDashboardApp/UI/Components/ModelKeyName.swift",
            "AIUsageDashboardWidgets/ProviderStatsWidget.swift",
            "AIUsageDashboardWidgets/ProviderStatsWidgetEntryView.swift"
        ].map { project.appendingPathComponent($0).path }
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["swiftc", "-D", "DEBUG", "-parse-as-library"]
            + sources + [main.path, "-o", executable.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw RenderError.compile(compiler.terminationStatus) }
        let runner = Process()
        runner.executableURL = executable
        let output = Pipe()
        runner.standardOutput = output
        try runner.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        runner.waitUntilExit()
        guard runner.terminationStatus == 0 else { throw RenderError.render(runner.terminationStatus) }
        return try JSONDecoder().decode(Renders.self, from: data)
    }

    private enum RenderError: Error { case compile(Int32), render(Int32) }

    private static let program = #"""
    import AppKit
    import SwiftUI
    import WidgetKit

    @main
    struct WidgetRenderMain {
        @MainActor static func main() throws {
            let defaults = UserDefaults.standard
            let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }
            let now = Date()
            var images: [String: Data] = [:]
            var environmentRenders: [String: Data] = [:]
            for state in ["live", "stale", "failure", "empty"] {
                var proofArguments = arguments
                proofArguments["TokeiWidgetProofState"] = state
                defaults.setVolatileDomain(proofArguments, forName: UserDefaults.argumentDomain)
                guard let snapshot = WidgetSnapshot.proofSnapshot(now: now) else {
                    throw RenderError.missingProof(state)
                }
                let entry = ProviderEntry(date: now, snapshot: snapshot, lowPower: false)
                // chronod measurements from the real Mac widget: m1max agent-runs/20261204-day/RUN.md:320.
                for (name, family, width) in [
                    ("small", WidgetFamily.systemSmall, CGFloat(164)),
                    ("medium", WidgetFamily.systemMedium, CGFloat(344))
                ] {
                    for (appearance, scheme) in [("light", ColorScheme.light), ("dark", ColorScheme.dark)] {
                        let filename = "\(state)-\(name)-\(appearance).png"
                        images[filename] = try render(entry: entry, family: family, scheme: scheme, width: width)
                        if state == "live", scheme == .light {
                            // Without an override, ImageRenderer's environment is systemMedium.
                            environmentRenders[name] = try render(
                                entry: entry, family: nil, scheme: scheme, width: width
                            )
                        }
                    }
                }
            }
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(
                Renders(images: images, environmentRenders: environmentRenders)
            ))
        }

        private enum RenderError: Error { case missingProof(String), missingImage(String) }

        @MainActor private static func render(
            entry: ProviderEntry, family: WidgetFamily?, scheme: ColorScheme, width: CGFloat
        ) throws -> Data {
            let widget = ProviderStatsWidgetEntryView(entry: entry, family: family)
            let background = ProviderStatsWidgetEntryView.containerColor(for: scheme)
            let content = widget
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "en_US"))
                // The off-host environment has zero margins; reserve the desktop host's standard inset.
                .padding(16)
                .frame(width: width, height: 164)
                // WidgetKit's container modifier is not drawn by ImageRenderer off-host.
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 27.88, style: .continuous))
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let image = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw RenderError.missingImage("\(String(describing: family))-\(scheme)")
            }
            return png
        }

        private struct Renders: Encodable {
            let images: [String: Data]
            let environmentRenders: [String: Data]
        }
    }
    """#
}

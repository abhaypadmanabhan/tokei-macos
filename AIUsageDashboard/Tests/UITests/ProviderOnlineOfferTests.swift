import XCTest

extension PopoverHeaderTests {
    func testOnlineOfferRedrawsWhenLiveSwitchChangesWithoutReplacingTheHost() throws {
        let plan = try String(contentsOf: app.appendingPathComponent(
            "UI/ProviderDetail/ProviderDetailView+Plan.swift"), encoding: .utf8)
        let line = try XCTUnwrap(plan.range(of: "struct OnlineOfferLine: View {"))
        let files = ["UI/Components/PadzyTheme.swift", "UI/Components/ProviderMetadata.swift",
                     "UI/Components/SavedAgeCopy.swift",
                     "UI/ProviderDetail/ProviderDetailQuota.swift"]
        let production = try files.map {
            try String(contentsOf: app.appendingPathComponent($0), encoding: .utf8)
        }.joined(separator: "\n") + "\n" + String(plan[line.lowerBound...])
        let output = try probe(production + "\n" + Self.onlineOfferProbe)
        XCTAssertTrue(output.contains("PASS off -> on -> off; unset Codex; no live switch"), output)
        print(output)
    }

    private static let onlineOfferProbe = #"""

    @main private enum Probe {
        @MainActor private static var windows: [NSWindow] = []
        @MainActor static func main() throws {
            _ = NSApplication.shared
            NSApp.appearance = NSAppearance(named: .aqua)
            defer { windows.forEach { $0.close() } }
            let suite = "TokeiOnlineOfferProbe.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            // The old decision reads .standard directly. Keep even that baseline path
            // inside the fixture, without writing the person's Tokei preferences.
            UserDefaults.standard.addSuite(named: suite)
            defer {
                UserDefaults.standard.removeSuite(named: suite)
                defaults.removePersistentDomain(forName: suite)
            }
            let key = ProviderMetadata.liveQuotaEnabledKey(for: .grok)!
            defaults.set(false, forKey: key)
            let host = makeHost(.grok, defaults: defaults)
            try expect("Enable online sync", in: host)
            defaults.set(true, forKey: key)
            try expect("Online sync is on. No reading yet.", in: host)
            defaults.set(false, forKey: key)
            try expect("Enable online sync", in: host)

            // A fresh Codex install retains the connector's default-on behavior.
            let codexKey = ProviderMetadata.liveQuotaEnabledKey(for: .codex)!
            precondition(defaults.object(forKey: codexKey) == nil)
            try expect("Online sync is on. No reading yet.", in: makeHost(.codex, defaults: defaults))
            try expect("Enable online sync", in: makeHost(.gemini, defaults: defaults))
            print("PASS off -> on -> off; unset Codex; no live switch")
        }

        @MainActor private static func makeHost(
            _ id: ProviderID, defaults: UserDefaults
        ) -> NSHostingView<some View> {
            let snapshot = ProviderSnapshot(providerID: id, displayName: id.rawValue,
                authStatus: .authenticated, quotaWindows: [], todayUsage: .unavailable, weekUsage: .unavailable)
            let quota = ProviderDetailQuota(snapshot: snapshot, snapshots: [snapshot])
            let view = OnlineOfferLine(providerID: id, quota: quota, action: {})
                .defaultAppStorage(defaults)
                .frame(width: 500, height: 80)
                .background(PadzyTheme.ground)
                .scaleEffect(2)
                .frame(width: 1000, height: 160)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 1000, height: 160)
            // SwiftUI publishes accessibility children once attached to a window.
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            windows.append(window)
            return host
        }

        // Read the live SwiftUI host's accessibility tree in process. This needs no
        // Accessibility grant or Vision model and still observes the displayed controls.
        @MainActor private static func accessibilityText(_ object: Any) -> [String] {
            guard let element = object as? NSAccessibilityProtocol else { return [] }
            let own = [element.accessibilityLabel(), element.accessibilityValue() as? String]
                .compactMap { $0 }
            return own + (element.accessibilityChildren() ?? []).flatMap { accessibilityText($0) }
        }

        @MainActor private static func expect(_ expected: String, in host: NSView) throws {
            let deadline = Date().addingTimeInterval(3)
            var rendered = ""
            repeat {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                host.layoutSubtreeIfNeeded()
                rendered = accessibilityText(host).joined(separator: " ")
                if rendered.contains(expected) {
                    print("RENDER \(rendered)")
                    return
                }
            } while Date() < deadline
            preconditionFailure("Expected rendered '\(expected)', got '\(rendered)'")
        }
    }
    """#
}

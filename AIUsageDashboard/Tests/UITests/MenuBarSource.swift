import Foundation

/// Read the popover composition across its presentation extensions in declaration order.
func menuBarSource(at url: URL) throws -> String {
    let folder = url.deletingLastPathComponent()
    return try ["MenuBarView.swift", "MenuBarView+Header.swift", "MenuBarView+Providers.swift",
                "MenuBarView+Quota.swift", "MenuBarView+Previews.swift"]
        .map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        .joined(separator: "\n")
}

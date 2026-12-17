import XCTest

extension PopoverHeaderTests {
    func testCopyCommandKeepsRenderedWidthDuringFeedbackAndReset() throws {
        let source = try String(contentsOf: app.appendingPathComponent("UI/Components/RouteNextView.swift"),
                                encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private struct RouteCommandButton:"))
        let button = String(source[start.lowerBound...])
        let style = try XCTUnwrap(button.range(of: ".buttonStyle(.bordered)"))
        let label: String
        if let labelStart = button.range(of: "label: {") {
            label = "Button {} " + button[labelStart.lowerBound..<style.lowerBound]
        } else {
            // The original production initializer lets the shorter title reclaim width.
            let begin = try XCTUnwrap(button.range(of: "Button("))
            let end = try XCTUnwrap(button[begin.lowerBound...].range(of: ") {"))
            label = String(button[begin.lowerBound..<end.upperBound]) + "}"
        }
        let program = #"""
        import AppKit
        import SwiftUI
        private struct Probe: View {
            let copiedAt: Date?
            var body: some View {
                /* BUTTON */
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
            }
        }
        @main private enum Main {
            @MainActor static func main() {
                _ = NSApplication.shared
                for copied in [false, true, false] {
                    let host = NSHostingView(rootView: Probe(copiedAt: copied ? Date() : nil))
                    print("SIZE \(host.fittingSize.width) \(host.fittingSize.height)")
                }
            }
        }
        """#.replacingOccurrences(of: "/* BUTTON */", with: label)
        let output = try probe(program)
        let sizes = output.split(separator: "\n").filter { $0.hasPrefix("SIZE ") }
            .map { $0.split(separator: " ").dropFirst().compactMap { Double($0) } }
        XCTAssertEqual(sizes.count, 3, output)
        let initial = try XCTUnwrap(sizes.first)
        for size in sizes {
            XCTAssertEqual(size, initial, "Feedback must not reflow the adjacent reason: \(output)")
        }
    }
}

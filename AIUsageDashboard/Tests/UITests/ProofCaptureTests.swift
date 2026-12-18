import XCTest

extension PopoverHeaderTests {
    func testProofCaptureWritesNonblankWindowPNGAndReadableClip() throws {
        let source = try String(contentsOf: app.appendingPathComponent("App/ProofCapture.swift"), encoding: .utf8)
        let output = try probe(source.replacingOccurrences(of: "#if DEBUG", with: "#if true") + #"""

        @main enum Probe {
            @MainActor static func main() async throws {
                _ = NSApplication.shared
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                    styleMask: [.borderless], backing: .buffered, defer: false)
                let view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
                view.wantsLayer = true
                view.layer?.backgroundColor = NSColor.red.cgColor
                let label = NSTextField(labelWithString: "Demo proof")
                label.frame = NSRect(x: 20, y: 30, width: 200, height: 50)
                view.addSubview(label)
                window.contentView = view
                window.orderFront(nil)
                let png = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                    .appendingPathComponent("proof.png")
                try ProofCapture.writePNG(view: view, to: png)
                guard let decoded = NSBitmapImageRep(data: try Data(contentsOf: png)) else {
                    fatalError("PNG unreadable")
                }
                let expected = view.convertToBacking(view.bounds).size
                precondition(decoded.pixelsWide == Int(expected.width) && decoded.pixelsHigh == Int(expected.height))
                let red = decoded.colorAt(x: 5, y: 5)!.usingColorSpace(.deviceRGB)!
                // AppKit applies the display's HDR/color profile while caching.
                precondition(red.redComponent > 0.8)
                precondition(red.redComponent > red.greenComponent + 0.4)
                precondition(red.redComponent > red.blueComponent + 0.4)
                let bytes = UnsafeBufferPointer(start: decoded.bitmapData!,
                    count: decoded.bytesPerRow * decoded.pixelsHigh)
                precondition(Set(bytes).count > 2)
                let mov = png.deletingPathExtension().appendingPathExtension("mov")
                try await ProofCapture.writeClip(view: view, to: mov, seconds: 0.5)
                let asset = AVURLAsset(url: mov)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                precondition(tracks.count == 1)
                let duration = try await asset.load(.duration)
                precondition(abs(duration.seconds - 0.5) < 0.11)
                let generator = AVAssetImageGenerator(asset: asset)
                let image = try generator.copyCGImage(at: .zero, actualTime: nil)
                precondition(image.width == decoded.pixelsWide && image.height == decoded.pixelsHigh)
                print("PASS window PNG dimensions, nonblank pixels and readable MOV")
            }
        }
        """#)
        XCTAssertTrue(output.contains("PASS window PNG"), output)
    }

    func testSlowDrawingClipUsesElapsedTime() throws {
        let source = try String(contentsOf: app.appendingPathComponent("App/ProofCapture.swift"), encoding: .utf8)
        let output = try probe(source.replacingOccurrences(of: "#if DEBUG", with: "#if true") + #"""

        @MainActor final class SlowView: NSView {
            override func draw(_ dirtyRect: NSRect) {
                Thread.sleep(forTimeInterval: 0.1)
                NSColor.red.setFill()
                dirtyRect.fill()
            }
        }
        @main enum Probe {
            @MainActor static func main() async throws {
                _ = NSApplication.shared
                let view = SlowView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
                let mov = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                    .appendingPathComponent("slow.mov")
                let start = ProcessInfo.processInfo.systemUptime
                try await ProofCapture.writeClip(view: view, to: mov, seconds: 2)
                let wall = ProcessInfo.processInfo.systemUptime - start
                let duration = try await AVURLAsset(url: mov).load(.duration).seconds
                print("Slow draw clip: wall=\(wall)s MOV=\(duration)s")
                precondition(abs(wall - 2) < 0.5, "Capture must finish within 0.5 s of requested duration")
                precondition(abs(duration - 2) < 0.5, "MOV must last within 0.5 s of requested duration")
                print("PASS slow drawing real-time clip")
            }
        }
        """#)
        print(output)
        XCTAssertTrue(output.contains("PASS slow drawing real-time clip"), output)
    }

    func testProofCaptureIsAbsentWithoutDebugCompilationCondition() throws {
        let source = try String(contentsOf: app.appendingPathComponent("App/ProofCapture.swift"), encoding: .utf8)
        // A duplicate declaration fails compilation if the production type leaks into Release.
        let releaseProbe = "\nenum ProofCapture {}\n"
            + "@main enum Probe { static func main() { print(\"PASS release excludes exporter\") } }"
        let output = try probe(source + releaseProbe)
        XCTAssertTrue(output.contains("PASS release excludes exporter"), output)
    }
}

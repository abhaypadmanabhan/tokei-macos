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

    func testPNGScaleRendersHalfPointStripesAndRejectsInvalidValues() throws {
        let source = try String(contentsOf: app.appendingPathComponent("App/ProofCapture.swift"), encoding: .utf8)
        let output = try probe(source.replacingOccurrences(of: "#if DEBUG", with: "#if true") + stripeProbe)
        XCTAssertTrue(output.contains("PASS native default"), output)
    }

    private var stripeProbe: String { #"""

        @MainActor final class Stripes: NSView {
            override func draw(_ dirtyRect: NSRect) {
                for column in 0..<32 {
                    (column.isMultiple(of: 2) ? NSColor.black : NSColor.white).setFill()
                    NSRect(x: CGFloat(column) / 2, y: 0, width: 0.5, height: 8).fill()
                }
            }
        }
        @main enum Probe {
            @MainActor static func main() throws {
                _ = NSApplication.shared
                let view = Stripes(frame: NSRect(x: 0, y: 0, width: 16, height: 8))
                let png = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                    .appendingPathComponent("stripes.png")
                UserDefaults.standard.removeObject(forKey: "TokeiProofScale")
                let old = try ProofCapture.frame(view: view)
                try ProofCapture.writePNG(view: view, to: png)
                let unchanged = NSBitmapImageRep(data: try Data(contentsOf: png))!
                precondition(unchanged.pixelsWide == old.pixelsWide && unchanged.pixelsHigh == old.pixelsHigh)
                for scale in ["1", "2"] {
                    UserDefaults.standard.set(scale, forKey: "TokeiProofScale")
                    try ProofCapture.writePNG(view: view, to: png)
                    let image = NSBitmapImageRep(data: try Data(contentsOf: png))!
                    let factor = Int(scale)!
                    precondition(image.pixelsWide == 16 * factor && image.pixelsHigh == 8 * factor)
                    if factor == 2 {
                        for x in 0..<32 {
                            let white = image.colorAt(x: x, y: 4)!.usingColorSpace(.deviceRGB)!.redComponent
                            precondition(x.isMultiple(of: 2) ? white < 0.1 : white > 0.9,
                                         "Half-point stripes must remain distinct at 2x")
                        }
                    }
                }
                for invalid in ["0", "3", "1.5", "banana", ""] {
                    let bad = png.deletingLastPathComponent().appendingPathComponent("invalid.png")
                    UserDefaults.standard.set(invalid, forKey: "TokeiProofScale")
                    do {
                        try ProofCapture.writePNG(view: view, to: bad)
                        fatalError("Invalid scale accepted")
                    } catch {
                        precondition(String(describing: error).contains("TokeiProofScale"))
                        precondition(!FileManager.default.fileExists(atPath: bad.path))
                    }
                }
                UserDefaults.standard.removeObject(forKey: "TokeiProofScale")
                print("PASS native default, explicit scales, distinct 2x stripes and invalid no-file")
            }
        }
        """#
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

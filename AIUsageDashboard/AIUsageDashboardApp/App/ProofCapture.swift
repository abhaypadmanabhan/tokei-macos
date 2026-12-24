#if DEBUG
import AppKit
import AVFoundation

/// Renders only our own view tree. Does not use screen capture APIs or permissions.
@MainActor
enum ProofCapture {
    static func start(windowID: String, defaults: UserDefaults = .standard) {
        let snapshot = defaults.string(forKey: "TokeiProofSnapshotOut")
        let clip = defaults.string(forKey: "TokeiProofClipOut")
        guard snapshot != nil || clip != nil else { return }
        let requested = defaults.double(forKey: "TokeiProofClipSeconds")
        Task { @MainActor in
            do {
                // Let route navigation, layout and the demo's first refresh settle.
                try await Task.sleep(nanoseconds: 3_000_000_000)
                guard let window = NSApp.windows.first(where: {
                    $0.identifier?.rawValue == windowID && $0.isVisible
                }), let view = window.contentView else { throw CaptureError.noWindow }
                if let snapshot { try writePNG(view: view, to: URL(fileURLWithPath: snapshot), defaults: defaults) }
                if let clip {
                    try await writeClip(view: view, to: URL(fileURLWithPath: clip),
                                        seconds: requested == 0 ? 5 : requested)
                }
                print("Tokei proof export complete")
            } catch {
                fputs("Tokei proof export failed: \(error)\n", stderr)
            }
        }
    }

    enum CaptureError: Error { case noWindow, noBitmap, invalidDuration, pixelBuffer, writerNotReady }

    static func frame(view: NSView) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CaptureError.noBitmap
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    enum ScaleError: Error, CustomStringConvertible {
        case invalidValue(String)
        var description: String {
            switch self {
            case .invalidValue(let value): return "TokeiProofScale must be 1 or 2 (got '\(value)')"
            }
        }
    }

    static func writePNG(view: NSView, to url: URL, defaults: UserDefaults = .standard) throws {
        let bitmap: NSBitmapImageRep
        if let value = defaults.string(forKey: "TokeiProofScale") {
            guard value == "1" || value == "2" else { throw ScaleError.invalidValue(value) }
            let scale = value == "2" ? 2 : 1
            view.layoutSubtreeIfNeeded()
            guard let scaled = NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(view.bounds.width * CGFloat(scale))),
                pixelsHigh: Int(ceil(view.bounds.height * CGFloat(scale))),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                throw CaptureError.noBitmap
            }
            // Point size tells AppKit to redraw into the requested pixel density.
            scaled.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: scaled)
            bitmap = scaled
        } else {
            bitmap = try frame(view: view)
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CaptureError.noBitmap
        }
        try data.write(to: url, options: .atomic)
    }

    static func writeClip(view: NSView, to url: URL, seconds: Double) async throws {
        guard seconds.isFinite, seconds > 0, seconds <= 60 else { throw CaptureError.invalidDuration }
        let started = ProcessInfo.processInfo.systemUptime
        let first = try frame(view: view)
        // H.264 requires even dimensions. Preserve the entire view, padding at most one pixel.
        let width = (first.pixelsWide + 1) / 2 * 2
        let height = (first.pixelsHigh + 1) / 2 * 2
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
                                         kCVPixelBufferWidthKey as String: width,
                                         kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CaptureError.writerNotReady }
        writer.startSession(atSourceTime: .zero)
        do {
            var nextBitmap: NSBitmapImageRep? = first
            while nextBitmap != nil || ProcessInfo.processInfo.systemUptime - started < seconds {
                let capturedAt = nextBitmap == nil ? ProcessInfo.processInfo.systemUptime - started : 0
                let bitmap = try nextBitmap ?? frame(view: view)
                nextBitmap = nil
                // Rendering can itself cross the deadline; never append beyond the clip end.
                guard capturedAt == 0 || ProcessInfo.processInfo.systemUptime - started < seconds else { break }
                guard input.isReadyForMoreMediaData else { throw CaptureError.writerNotReady }
                guard let image = bitmap.cgImage, let pool = adaptor.pixelBufferPool else {
                    throw CaptureError.pixelBuffer
                }
                let buffer = try pixelBuffer(image: image, pool: pool, width: width, height: height)
                let timestamp = CMTime(seconds: capturedAt, preferredTimescale: 600)
                guard adaptor.append(buffer, withPresentationTime: timestamp) else {
                    throw writer.error ?? CaptureError.writerNotReady
                }
                let remaining = seconds - (ProcessInfo.processInfo.systemUptime - started)
                if remaining > 0 {
                    try await Task.sleep(nanoseconds: UInt64(min(0.1, remaining) * 1_000_000_000))
                }
            }
            writer.endSession(atSourceTime: CMTime(seconds: seconds, preferredTimescale: 600))
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CaptureError.writerNotReady }
        } catch {
            writer.cancelWriting()
            throw error
        }
    }
    private static func pixelBuffer(image: CGImage, pool: CVPixelBufferPool,
                                    width: Int, height: Int) throws -> CVPixelBuffer {
        var output: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
              let buffer = output else { throw CaptureError.pixelBuffer }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
        guard let context else {
            CVPixelBufferUnlockBaseAddress(buffer, [])
            throw CaptureError.pixelBuffer
        }
        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

}
#endif

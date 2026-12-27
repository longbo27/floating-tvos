import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Called on the QA worker only, after the enhanced frame's GPU writes have completed.
enum FrameComparison {
    static func compare(source: CVPixelBuffer, enhanced: CVPixelBuffer, timestamp: Double) {
        guard timestamp.isFinite, timestamp >= 0, timestamp < Double(Int32.max) else { return }
        let second = Int(timestamp.rounded())
        let capture = reserveCrop(second)
        let time = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), timestamp)
        guard let (m, crop) = sample(source, enhanced, capture: capture) else {
            print("[TVProbe] detail time=\(time) n=0 srcFormat=\(CVPixelBufferGetPixelFormatType(source)) outFormat=\(CVPixelBufferGetPixelFormatType(enhanced))")
            fflush(stdout)
            return
        }
        // Compression and file I/O must not hold either pixel buffer locked.
        let written = crop.map { writeCrop($0, second: second) } ?? false
        let stats = String(
            format: "edgeB=%.3f edgeE=%.3f edgeGainPct=%.3f detailB=%.3f detailE=%.3f biasY=%.3f maeY=%.3f overshootPct=%.3f",
            locale: Locale(identifier: "en_US_POSIX"), m.edgeBaseline, m.edgeEnhanced, m.edgeGainPercent,
            m.detailBaseline, m.detailEnhanced, m.bias, m.meanAbsoluteDifference, m.overshootPercent
        )
        print("[TVProbe] detail time=\(time) n=\(m.samples) edgeN=\(m.edgeSamples) \(stats) peakY=\(m.peakOvershoot) crop=\(written ? 1 : 0)")
        fflush(stdout)
    }

    private static func sample(_ source: CVPixelBuffer, _ enhanced: CVPixelBuffer,
                               capture: Bool) -> (FrameMetrics, [UInt8]?)? {
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        guard CVPixelBufferGetPixelFormatType(source) == format,
              CVPixelBufferGetPixelFormatType(enhanced) == format,
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(enhanced, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(enhanced, .readOnly) }
        guard let input = luma(source), let output = luma(enhanced) else { return nil }
        let metrics = FrameMetrics.measure(source: input, enhanced: output)
        let crop = capture ? FrameMetrics.centerCrop(source: input, enhanced: output) : nil
        return (metrics, crop)
    }

    private static func luma(_ buffer: CVPixelBuffer) -> FrameMetrics.Plane? {
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let bytes = UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: height * stride)
        return FrameMetrics.Plane(bytes, width: width, height: height, stride: stride)
    }

    private static func reserveCrop(_ second: Int) -> Bool {
        #if os(tvOS) && !targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard env["FLOATING_TV_CHECK"] == "1", env["FLOATING_TV_COMPARE"] == "1" else { return false }
        return slots.reserve(second)
        #else
        return false
        #endif
    }

    private static let slots = CropSlots()
    private final class CropSlots: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = Set<Int>()
        func reserve(_ second: Int) -> Bool {
            lock.withLock { seconds.count < 3 && seconds.insert(second).inserted }
        }
    }

    private static func writeCrop(_ pixels: [UInt8], second: Int) -> Bool {
        let width = FrameMetrics.cropWidth * 2, height = FrameMetrics.cropHeight
        let png = NSMutableData()
        guard pixels.count == width * height,
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("FloatingDetail-\(second).png")
        do {
            try (png as Data).write(to: path, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

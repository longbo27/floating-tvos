import AVFoundation
import Vision
import CoreML

/// Samples the playing video locally. Only normalized rectangles survive the Vision request.
@MainActor
final class FaceAvoidance {
    private weak var item: AVPlayerItem?
    private let output: AVPlayerItemVideoOutput
    private var job: Task<Void, Never>?
    private var lastSample: ContinuousClock.Instant?
    private var previousTime: Double?
    private var detectionTime = -Double.infinity
    private var faces: [CGRect] = []
    private var retryAfter: ContinuousClock.Instant?
    var unavailable: (() -> Void)?

    init(item: AVPlayerItem) {
        self.item = item
        // Accept the decoder's native format; the output is additional to AVKit rendering.
        if #available(tvOS 26.0, macOS 26.0, *) {
            output = AVPlayerItemVideoOutput(pixelBufferAttributes: CVPixelBufferAttributes())
        } else {
            output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        }
        output.suppressesPlayerRendering = false
        item.add(output)
    }

    func stop() {
        job?.cancel()
        item?.remove(output)
        item = nil
        faces.removeAll()
    }

    deinit {
        job?.cancel()
        item?.remove(output)
    }

    func tick(seconds: Double, in bounds: CGRect) -> [CGRect] {
        guard let item, item.status == .readyToPlay, seconds.isFinite, seconds >= 0,
              !bounds.isEmpty, !bounds.isInfinite else { return [] }
        let size = item.presentationSize
        guard size.width > 0, size.height > 0 else { return [] }
        let delta = previousTime.map { seconds - $0 }
        previousTime = seconds
        if let delta, delta < -0.15 || delta > 1.5 {
            // Hold the in-flight slot until the worker exits. Its pre-seek result is discarded.
            job?.cancel()
            faces.removeAll()
        }

        let interval: Duration
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: interval = .seconds(1)
        case .fair: interval = .seconds(2)
        default:
            job?.cancel()
            faces.removeAll()
            return []
        }

        let now = ContinuousClock.now
        if let retryAfter, now < retryAfter { return [] }
        if job == nil, let delta, delta > 0, lastSample.map({ now - $0 >= interval }) ?? true {
            lastSample = now
            job = Task.detached(priority: .utility) { [weak self, output] in
                let boxes = autoreleasepool {
                    Self.detect(output, at: CMTime(seconds: seconds, preferredTimescale: 600))
                }
                await self?.finish(boxes, at: seconds)
            }
        }

        guard !faces.isEmpty, abs(seconds - detectionTime) < 2.5 else { return [] }
        let video = AVMakeRect(aspectRatio: size, insideRect: bounds)
        return faces.compactMap { box in
            // Vision's origin is the lower left. Leave room for small movements between samples.
            let rect = CGRect(x: video.minX + box.minX * video.width,
                              y: video.minY + (1 - box.maxY) * video.height,
                              width: box.width * video.width, height: box.height * video.height)
            let padded = rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.2).intersection(video)
            return padded.isEmpty ? nil : padded
        }
    }

    private func finish(_ boxes: [CGRect]?, at seconds: Double) {
        job = nil
        guard item != nil, !Task.isCancelled else { return }
        guard let boxes else {
            if retryAfter == nil { unavailable?() }
            retryAfter = .now.advanced(by: .seconds(60))
            faces.removeAll()
            return
        }
        retryAfter = nil
        faces = boxes
        detectionTime = seconds
    }

    private nonisolated static func detect(_ output: AVPlayerItemVideoOutput, at time: CMTime) -> [CGRect]? {
        guard !Task.isCancelled, output.hasNewPixelBuffer(forItemTime: time) else { return [] }
        if #available(tvOS 26.0, macOS 26.0, *) {
            let buffer = output.pixelBufferAndDisplayTime(forItemTime: time).pixelBuffer
            guard let buffer else { return [] }
            return buffer.withUnsafeBuffer { detect($0) }
        }
        guard let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return [] }
        return detect(buffer)
    }

    private nonisolated static func detect(_ buffer: CVPixelBuffer) -> [CGRect]? {
        guard !Task.isCancelled else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        request.preferBackgroundProcessing = true
        #if targetEnvironment(simulator)
        // Simulators may advertise GPU inference without a usable Vision inference context.
        if let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { return true }; return false }) {
            request.setComputeDevice(cpu, for: .main)
        }
        #endif
        do {
            try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([request])
            return (request.results ?? []).lazy.filter { $0.confidence >= 0.5 }.prefix(12).map(\.boundingBox)
        } catch {
            return nil
        }
    }
}

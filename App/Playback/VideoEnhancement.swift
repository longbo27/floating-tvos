import AVFoundation
import VideoToolbox

/// Only the video samples pass through this compositor. AVKit owns the clock, audio, controls and overlay.
enum VideoEnhancement {
    static let preference = "video.enhance.automatic"
    static let compare = TVPlaybackProbe.enabled && ProcessInfo.processInfo.environment["FLOATING_TV_COMPARE"] == "1"
    static var forced: Bool? {
        guard compare else { return nil }
        switch ProcessInfo.processInfo.environment["FLOATING_TV_MODE"] {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }
    enum Event: Sendable {
        case live(EnhancementPlan)
        case bypass(String)
    }
    typealias Notice = @MainActor @Sendable (Event) -> Void

    static func prepare(_ asset: AVAsset, notice: @escaping Notice) async throws -> AVVideoComposition? {
        #if compiler(>=6.2) && !targetEnvironment(simulator)
        guard #available(tvOS 26, *), ProcessInfo.processInfo.thermalState.rawValue < 2,
              let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (dimensions, transform, fps, formats) = try await track.load(.naturalSize, .preferredTransform,
                                                                         .nominalFrameRate, .formatDescriptions)
        let duration = try await asset.load(.duration)
        let characteristics = try await track.load(.mediaCharacteristics)
        guard transform.isIdentity, duration.isNumeric, duration.seconds > 0,
              dimensions.width > 0, dimensions.height > 0, dimensions.width <= 1920, dimensions.height <= 1920,
              !characteristics.contains(.containsHDRVideo), !formats.isEmpty else { return nil }
        let w = Int(dimensions.width), h = Int(dimensions.height)
        guard formats.allSatisfy({ f in
            let s = CMVideoFormatDescriptionGetDimensions(f)
            let transfer = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            return s.width == w && s.height == h && transfer != kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String
                 && transfer != kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
        }) else { return nil }
        try Task.checkCancellation()
        let id = track.trackID
        let prewarm = Task.detached(priority: .userInitiated) { () throws -> ScaleInstruction? in
            let factors = LowLatencyScaler.supportedFactors(width: w, height: h)
            let spatial = w == 1920 && h == 1080 && SpatialVideoScaler.supported
            guard let plan = EnhancementPlan.select(width: w, height: h, fps: fps, sdr: true,
                                                    supported: factors, spatial: spatial) else { return nil }
            if TVPlaybackProbe.enabled {
                print("[TVProbe] planning engine=\(plan.engine.rawValue) input=\(w)x\(h) fps=\(fps) factor=\(plan.factor)")
            }
            do {
                return try ScaleInstruction(id: id, duration: duration, plan: plan, notice: notice)
            } catch {
                guard let fallback = plan.neuralFallback else { throw error }
                if TVPlaybackProbe.enabled { print("[TVProbe] preflight=failed retry=neuralGPU") }
                return try ScaleInstruction(id: id, duration: duration, plan: fallback, notice: notice)
            }
        }
        guard let instruction = try await prewarm.value else { return nil }
        try Task.checkCancellation()
        let plan = instruction.plan
        let config = AVVideoComposition.Configuration(
            customVideoCompositorClass: VideoScalerCompositor.self,
            frameDuration: CMTime(seconds: 1 / Double(fps), preferredTimescale: 60000),
            instructions: [instruction],
            renderSize: CGSize(width: plan.outputWidth, height: plan.outputHeight),
            sourceTrackIDForFrameTiming: id
        )
        return AVVideoComposition(configuration: config)
        #else
        return nil
        #endif
    }
}

private protocol ScaleProcessor: AnyObject {
    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws
    func stop()
}
extension LowLatencyScaler: ScaleProcessor {}
extension ProjectionScaler: ScaleProcessor {}
extension SpatialVideoScaler: ScaleProcessor {}

/// State is scoped to a single composition. One queue serializes the processor even during a seek.
private final class ScaleInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let requiredSourceTrackIDs: [NSValue]?
    let trackID: CMPersistentTrackID
    let plan: EnhancementPlan
    let queue = DispatchQueue(label: "Floating.video.enhance", qos: .userInitiated)
    private let processor: ScaleProcessor
    private let notice: VideoEnhancement.Notice
    private var budget: FrameBudget
    private var failed = false
    private var frames = 0
    private var totalMS = 0.0
    private var slowest = 0.0
    private var samples = [12.0, 35.0, 60.0]

    init(id: CMPersistentTrackID, duration: CMTime, plan: EnhancementPlan,
         notice: @escaping VideoEnhancement.Notice) throws {
        self.plan = plan
        self.notice = notice
        trackID = id
        requiredSourceTrackIDs = [NSNumber(value: id)]
        timeRange = CMTimeRange(start: .zero, duration: duration)
        budget = FrameBudget(fps: plan.fps)
        switch plan.engine {
        case .videoToolbox:
            processor = try LowLatencyScaler(width: plan.width, height: plan.height, scale: plan.factor)
        case .neuralGPU:
            processor = try ProjectionScaler()
        case .metalFX:
            processor = try SpatialVideoScaler(width: plan.width, height: plan.height, scale: plan.factor)
        }
    }

    deinit {
        let scaler = processor
        queue.async { scaler.stop() }
    }

    func render(_ request: AVAsynchronousVideoCompositionRequest) {
        guard !failed else { request.finishCancelledRequest(); return }
        let time = request.compositionTime
        guard let src = request.sourceFrame(byTrackID: trackID),
              let dst = request.renderContext.newPixelBuffer() else {
            abort("无法获取画面缓冲", request)
            return
        }
        do {
            let start = ProcessInfo.processInfo.systemUptime
            try processor.process(src, into: dst, time: time)
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            if frames == 0 {
                Task { @MainActor [notice, plan] in notice(.live(plan)) }
            }
            frames += 1
            if TVPlaybackProbe.enabled {
                totalMS += ms
                slowest = max(ms, slowest)
                if frames == 1 || frames.isMultiple(of: 150) {
                    print("[TVProbe] enhanced frames=\(frames) pts=\(time.seconds) meanMS=\(totalMS/Double(frames)) maxMS=\(slowest) output=\(CVPixelBufferGetWidth(dst))x\(CVPixelBufferGetHeight(dst))")
                }
                if VideoEnhancement.compare, let target = samples.first, time.seconds >= target {
                    samples.removeFirst()
                    DispatchQueue.global(qos: .utility).async {
                        FrameComparison.compare(source: src, enhanced: dst, timestamp: time.seconds)
                    }
                }
            }
            request.finish(withComposedVideoFrame: dst)
            if budget.shouldStop(milliseconds: ms) { bypass("增强处理速度不足") }
            if frames.isMultiple(of: 30), ProcessInfo.processInfo.thermalState.rawValue >= 2 {
                bypass("设备温度偏高")
            }
        } catch {
            if TVPlaybackProbe.enabled {
                let e = error as NSError
                print("[TVProbe] scaleError type=\(e.domain) code=\(e.code) source=\(CVPixelBufferGetWidth(src))x\(CVPixelBufferGetHeight(src)) destination=\(CVPixelBufferGetWidth(dst))x\(CVPixelBufferGetHeight(dst))")
            }
            abort("画质增强暂不可用", request)
        }
    }

    private func abort(_ reason: String, _ request: AVAsynchronousVideoCompositionRequest) {
        bypass(reason)
        request.finishCancelledRequest()
    }
    private func bypass(_ reason: String) {
        guard !failed else { return }
        failed = true
        Task { @MainActor [notice] in notice(.bypass(reason)) }
    }
}

private final class VideoScalerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private let group = DispatchGroup()

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange],
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let instruction = request.videoCompositionInstruction as? ScaleInstruction else {
            request.finishCancelledRequest()
            return
        }
        let ticket = lock.withLock { group.enter(); return generation }
        instruction.queue.async { [self] in
            defer { group.leave() }
            if lock.withLock({ ticket == generation }) {
                autoreleasepool { instruction.render(request) }
            } else { request.finishCancelledRequest() }
        }
    }
    func cancelAllPendingVideoCompositionRequests() {
        lock.withLock { generation += 1 }
        group.wait()
    }
}

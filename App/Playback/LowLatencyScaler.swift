import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Own and use this instance on the compositor's serial background queue.
final class LowLatencyScaler {
    private var session: ScalerSession?
    private struct Size: Hashable {
        let width, height: Int
        let scale: Float
    }
    /// Some tvOS versions report a supported factor even when the model cannot execute.
    /// Avoid repeating a slow model startup until the next application launch.
    private final class FailedProbes: @unchecked Sendable {
        private let lock = NSLock()
        private var failures = Set<Size>()
        func contains(_ key: Size) -> Bool { lock.withLock { failures.contains(key) } }
        func record(_ key: Size) { lock.withLock { _ = failures.insert(key) } }
    }
    private static let failed = FailedProbes()

    static func supportedFactors(width: Int, height: Int) -> [Float] {
        #if os(tvOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        if #available(tvOS 26, *),
           width > 0, height > 0, width <= Int32.max, height <= Int32.max,
           width.isMultiple(of: 2), height.isMultiple(of: 2),
           VTLowLatencySuperResolutionScalerConfiguration.isSupported {
            return VTLowLatencySuperResolutionScalerConfiguration
                .supportedScaleFactors(frameWidth: width, frameHeight: height)
                .filter { $0.isFinite && $0 > 1 }
                .sorted()
        }
        #endif
        return []
    }

    init(width: Int, height: Int, scale: Float) throws {
        #if os(tvOS) && !targetEnvironment(simulator) && compiler(>=6.2)
        if #available(tvOS 26, *), !Thread.isMainThread,
           Self.supportedFactors(width: width, height: height).contains(scale) {
            let key = Size(width: width, height: height, scale: scale)
            guard !Self.failed.contains(key) else { throw ScalerFailure.unsupported }
            do {
                let engine = try NativeScalerSession(width: width, height: height, scale: scale)
                try engine.preflight()
                session = engine
            } catch {
                Self.failed.record(key)
                throw error
            }
            return
        }
        #endif
        throw ScalerFailure.unsupported
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws {
        guard let session, !Thread.isMainThread, time.isNumeric else { throw ScalerFailure.invalidFrame }
        try session.process(source, into: destination, time: time)
    }

    func stop() {
        session?.stop()
        session = nil
    }

    deinit { stop() }
}

private enum ScalerFailure: Error {
    case unsupported, invalidFrame, invalidAttributes, bufferAllocation, conversion(OSStatus)
    case preflightTimeout, frameTimeout
}

private protocol ScalerSession: AnyObject {
    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws
    func stop()
}

#if os(tvOS) && !targetEnvironment(simulator) && compiler(>=6.2)
@available(tvOS 26, *)
private final class NativeScalerSession: ScalerSession, @unchecked Sendable {
    // Exactly one request at a time. Dispatch hands ownership to the worker, then the
    // group hands it back only after completion. A timed-out session is never reused.
    private let worker = DispatchQueue(label: "Floating.video.vt", qos: .userInitiated)
    private let inFlight = DispatchGroup()
    private let configuration: VTLowLatencySuperResolutionScalerConfiguration
    private let processor = VTFrameProcessor()
    private let input: ScalerBuffer
    private let output: ScalerBuffer
    private var transfer: VTPixelTransferSession?
    private var started = false
    private var stopped = false
    private var pendingSource: CVPixelBuffer?
    private var pendingDestination: CVPixelBuffer?
    private var failure: Error?

    init(width: Int, height: Int, scale: Float) throws {
        configuration = VTLowLatencySuperResolutionScalerConfiguration(
            frameWidth: width, frameHeight: height, scaleFactor: scale
        )
        let supported = configuration.supportedPixelFormats
        input = try ScalerBuffer(width: width, height: height,
                                 requirements: configuration.sourcePixelBufferAttributes,
                                 candidates: ScalerBuffer.formats.filter(supported.contains))
        // Prefer matching input and output formats, respecting separate destination constraints.
        let firstChoice = input.format
        output = try ScalerBuffer(width: Int((Double(width) * Double(scale)).rounded()),
                                  height: Int((Double(height) * Double(scale)).rounded()),
                                  requirements: configuration.destinationPixelBufferAttributes,
                                  candidates: [firstChoice] + ScalerBuffer.formats.filter { $0 != firstChoice })
    }

    /// Some devices advertise a supported configuration but fail on the first inference.
    /// Exercise the full NV12 path before the compositor sees any real video.
    func preflight() throws {
        let deadline = DispatchTime.now() + .seconds(1)
        inFlight.enter()
        worker.async { [self] in
            do {
                try processor.startSession(configuration: configuration)
                started = true
                pendingSource = try input.testSurface(neutral: true)
                pendingDestination = try output.testSurface(neutral: false)
                try submit(time: CMTime(value: -1, timescale: 60000))
            } catch { finish(error) }
        }
        try wait(until: deadline, timeout: .preflightTimeout)
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws {
        guard !stopped else { throw ScalerFailure.invalidFrame }
        let deadline = DispatchTime.now() + .milliseconds(200)
        pendingSource = source
        pendingDestination = destination
        inFlight.enter()
        worker.async { [self] in
            do { try submit(time: time) } catch { finish(error) }
        }
        try wait(until: deadline, timeout: .frameTimeout)
    }

    private func wait(until deadline: DispatchTime, timeout: ScalerFailure) throws {
        guard inFlight.wait(timeout: deadline) == .success else {
            stop()
            throw timeout
        }
        if let failure {
            stop()
            throw failure
        }
    }

    private func submit(time: CMTime) throws {
        guard let source = pendingSource, let destination = pendingDestination else {
            throw ScalerFailure.invalidFrame
        }
        let src = try input.buffer(for: source)
        let dst = try output.buffer(for: destination)
        if src !== source { try convert(source, into: src) }
        if dst !== destination { CVBufferRemoveAllAttachments(dst) }
        guard let from = VTFrameProcessorFrame(buffer: src, presentationTimeStamp: time),
              let to = VTFrameProcessorFrame(buffer: dst, presentationTimeStamp: time) else {
            throw ScalerFailure.invalidFrame
        }
        let parameters = VTLowLatencySuperResolutionScalerParameters(sourceFrame: from, destinationFrame: to)
        // Retain the whole session (including both compositor surfaces and any
        // scratch buffers) through the callback even if the caller already timed out.
        processor.process(parameters: parameters) { [self] result, error in
            if let error { finish(error); return }
            guard let frame = result.destinationFrame else {
                finish(ScalerFailure.invalidFrame)
                return
            }
            do {
                try writeBack(frame.buffer)
                finish(nil)
            } catch { finish(error) }
        }
    }

    private func finish(_ error: Error?) {
        failure = error
        pendingSource = nil
        pendingDestination = nil
        inFlight.leave()
    }

    private func writeBack(_ dst: CVPixelBuffer) throws {
        guard let source = pendingSource, let destination = pendingDestination else {
            throw ScalerFailure.invalidFrame
        }
        if dst !== destination { try convert(dst, into: destination) }
        // The original clean aperture/geometry describes the unscaled raster, so copy
        // only the source color description onto the final video-range NV12 frame.
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
            }
        }
    }

    private func convert(_ source: CVPixelBuffer, into destination: CVPixelBuffer) throws {
        if transfer == nil {
            let status = VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
            guard status == noErr, let transfer else { throw ScalerFailure.conversion(status) }
            VTSessionSetProperty(transfer, key: kVTPixelTransferPropertyKey_RealTime, value: kCFBooleanTrue)
        }
        guard let transfer else { throw ScalerFailure.invalidAttributes }
        let status = VTPixelTransferSessionTransferImage(transfer, from: source, to: destination)
        guard status == noErr else { throw ScalerFailure.conversion(status) }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        // Neither the compositor nor the main thread waits for a stuck VT session.
        inFlight.notify(queue: worker) { [self] in
            if started { processor.endSession() }
            if let transfer { VTPixelTransferSessionInvalidate(transfer) }
            transfer = nil
        }
    }
}

/// Each end reuses at most one scratch IOSurface. Compatible compositor buffers pass through.
private final class ScalerBuffer {
    private static let nv12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    static let formats = [
        nv12, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
        kCVPixelFormatType_32BGRA
    ]

    let format: OSType
    private let width: Int
    private let height: Int
    private let attributes: CFDictionary
    private var scratch: CVPixelBuffer?

    init(width: Int, height: Int, requirements: [String: Any], candidates: [OSType]) throws {
        self.width = width
        self.height = height
        for candidate in candidates {
            let requested: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: candidate,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            var resolved: CFDictionary?
            let status = CVPixelBufferCreateResolvedAttributesDictionary(
                nil, [requirements, requested] as CFArray, &resolved
            )
            if status == kCVReturnSuccess, let resolved {
                format = candidate
                attributes = resolved
                return
            }
        }
        throw ScalerFailure.invalidAttributes
    }

    func testSurface(neutral: Bool) throws -> CVPixelBuffer {
        let options: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var surface: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, Self.nv12, options as CFDictionary, &surface)
        guard status == kCVReturnSuccess, let surface else { throw ScalerFailure.bufferAllocation }
        if neutral {
            guard CVPixelBufferLockBaseAddress(surface, []) == kCVReturnSuccess else {
                throw ScalerFailure.bufferAllocation
            }
            defer { CVPixelBufferUnlockBaseAddress(surface, []) }
            for plane in 0..<2 {
                guard let base = CVPixelBufferGetBaseAddressOfPlane(surface, plane) else {
                    throw ScalerFailure.invalidFrame
                }
                let bytes = CVPixelBufferGetBytesPerRowOfPlane(surface, plane)
                    * CVPixelBufferGetHeightOfPlane(surface, plane)
                memset(base, plane == 0 ? 126 : 128, bytes)
            }
        }
        return surface
    }

    func buffer(for buffer: CVPixelBuffer) throws -> CVPixelBuffer {
        guard CVPixelBufferGetWidth(buffer) == width, CVPixelBufferGetHeight(buffer) == height,
              CVPixelBufferGetPixelFormatType(buffer) == Self.nv12 else {
            throw ScalerFailure.invalidFrame
        }
        if format == Self.nv12, CVPixelBufferGetIOSurface(buffer) != nil,
           CVPixelBufferIsCompatibleWithAttributes(buffer, attributes) {
            return buffer
        }
        if let scratch { return scratch }
        var storage: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, format, attributes, &storage)
        guard status == kCVReturnSuccess, let storage else { throw ScalerFailure.bufferAllocation }
        scratch = storage
        return storage
    }
}
#endif

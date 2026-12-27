import CoreMedia
import CoreVideo
import Foundation

#if os(tvOS) && canImport(MetalFX) && !targetEnvironment(simulator)
import CoreImage
import Metal
import MetalFX
#endif

/// Single-pass spatial enhancement for native 1080p SDR on the compositor's serial queue.
final class SpatialVideoScaler {
    private enum Failure: Error { case unavailable, incompatibleFrame, rendering }
    private typealias Render = (CVPixelBuffer, CVPixelBuffer) throws -> Void
    private var render: Render?

    static var supported: Bool {
        #if os(tvOS) && canImport(MetalFX) && !targetEnvironment(simulator)
        if #available(tvOS 27.1, *) { return supportedDevice != nil }
        #endif
        return false
    }

    init(width: Int, height: Int, scale: Float) throws {
        guard width == 1920, height == 1080, scale == 2 else { throw Failure.incompatibleFrame }
        #if os(tvOS) && canImport(MetalFX) && !targetEnvironment(simulator)
        if #available(tvOS 27.1, *), let device = Self.supportedDevice {
            render = try Self.makeRenderer(device: device, width: width, height: height)
            return
        }
        #endif
        throw Failure.unavailable
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws {
        guard let render else { throw Failure.unavailable }
        try autoreleasepool { try render(source, destination) }
    }

    func stop() {
        render = nil
    }
}

#if os(tvOS) && canImport(MetalFX) && !targetEnvironment(simulator)
@available(tvOS 27.1, *)
private extension SpatialVideoScaler {
    static var supportedDevice: MTLDevice? {
        guard NSClassFromString("MTLFXSpatialScalerDescriptor") != nil,
              let device = MTLCreateSystemDefaultDevice(),
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else { return nil }
        return device
    }

    private static func makeRenderer(device: MTLDevice, width: Int, height: Int) throws -> Render {
        let descriptor = MTLFXSpatialScalerDescriptor()
        descriptor.inputWidth = width
        descriptor.inputHeight = height
        descriptor.outputWidth = width * 2
        descriptor.outputHeight = height * 2
        descriptor.colorTextureFormat = .bgra8Unorm
        descriptor.outputTextureFormat = .bgra8Unorm
        descriptor.colorProcessingMode = .perceptual
        guard let queue = device.makeCommandQueue(),
              let scaler = descriptor.makeSpatialScaler(device: device),
              let rgb = CGColorSpace(name: CGColorSpace.sRGB),
              let rec709 = CGColorSpace(name: CGColorSpace.itur_709) else { throw Failure.unavailable }

        func texture(_ w: Int, _ h: Int, usage: MTLTextureUsage) throws -> MTLTexture {
            let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w,
                                                                height: h, mipmapped: false)
            spec.storageMode = .private
            spec.usage = usage
            guard let texture = device.makeTexture(descriptor: spec) else { throw Failure.unavailable }
            return texture
        }
        let input = try texture(width, height, usage: scaler.colorTextureUsage.union([.shaderWrite, .renderTarget]))
        let output = try texture(width * 2, height * 2, usage: scaler.outputTextureUsage.union(.shaderRead))
        scaler.colorTexture = input
        scaler.inputContentWidth = width
        scaler.inputContentHeight = height
        scaler.outputTexture = output
        let context = CIContext(mtlCommandQueue: queue, options: [.cacheIntermediates: false, .workingColorSpace: rgb])

        return { source, destination in
            guard CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  CVPixelBufferGetPixelFormatType(destination) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                  CVPixelBufferGetWidth(source) == width, CVPixelBufferGetHeight(source) == height,
                  CVPixelBufferGetWidth(destination) == output.width,
                  CVPixelBufferGetHeight(destination) == output.height else { throw Failure.incompatibleFrame }
            let space = CVImageBufferGetColorSpace(source)?.takeUnretainedValue() ?? rec709
            let transfer = CVBufferCopyAttachment(source, kCVImageBufferTransferFunctionKey, nil)
                ?? kCVImageBufferTransferFunction_ITU_R_709_2
            guard !space.isHDR(), !CFEqual(transfer, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ),
                  !CFEqual(transfer, kCVImageBufferTransferFunction_ITU_R_2100_HLG) else {
                throw Failure.incompatibleFrame
            }
            // Carry colorimetry only. Aperture and other size-dependent metadata cannot be copied unchanged.
            let primaries = CVBufferCopyAttachment(source, kCVImageBufferColorPrimariesKey, nil)
                ?? kCVImageBufferColorPrimaries_ITU_R_709_2
            let matrix = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, nil)
                ?? kCVImageBufferYCbCrMatrix_ITU_R_709_2
            CVBufferSetAttachment(destination, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
            CVBufferSetAttachment(destination, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            CVBufferSetAttachment(destination, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)

            guard let commands = queue.makeCommandBuffer() else { throw Failure.rendering }
            let frame = CIImage(cvPixelBuffer: source, options: [.colorSpace: space])
            let target = CIRenderDestination(mtlTexture: input, commandBuffer: commands)
            target.colorSpace = rgb
            target.isFlipped = false // Match CIImage(mtlTexture:) at the other end of the scaler.
            let upload = try context.startTask(toRender: frame, to: target)
            scaler.encode(commandBuffer: commands)
            commands.commit()
            // The compositor may immediately recycle the buffers, even when conversion throws.
            defer { if commands.status != .completed { commands.waitUntilCompleted() } }

            // Queue the RGB → NV12 conversion behind MetalFX, then wait before returning the frame to AVKit.
            guard let scaled = CIImage(mtlTexture: output, options: [.colorSpace: rgb]) else {
                throw Failure.rendering
            }
            let result = CIRenderDestination(pixelBuffer: destination)
            result.colorSpace = space
            result.isFlipped = true
            let conversion = try context.startTask(toRender: scaled, to: result)
            _ = try conversion.waitUntilCompleted()
            _ = try upload.waitUntilCompleted()
            if let error = commands.error { throw error }
        }
    }
}
#endif

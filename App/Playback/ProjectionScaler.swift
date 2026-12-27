import Foundation
import Metal
import CoreVideo
import CoreMedia

/// Luma residual inference. Each GPU thread reconstructs a 3×3 tile from 4×4
/// input samples, with no full-frame feature maps or intermediate RGB surfaces.
final class ProjectionScaler {
    private enum Failure: Error { case unsupported, buffer, render }
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let model: MTLBuffer
    private let cache: CVMetalTextureCache

    init() throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else {
            throw Failure.unsupported
        }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, gpu, nil, &cache) == kCVReturnSuccess, let cache else {
            throw Failure.buffer
        }
        self.cache = cache
        self.queue = queue
        let library = try gpu.makeLibrary(source: Self.kernel, options: nil)
        guard let function = library.makeFunction(name: "reconstruct") else { throw Failure.unsupported }
        self.pipeline = try gpu.makeComputePipelineState(function: function)
        let weights = (ProjectionWeights.hidden + ProjectionWeights.output).map { Float16($0) }
        guard weights.count == 24 * 16 + 9 * 24,
              let model = weights.withUnsafeBytes({ raw in
                  gpu.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
              }) else { throw Failure.buffer }
        self.model = model
    }

    private func plane(_ buffer: CVPixelBuffer, _ i: Int, _ write: Bool) throws -> CVMetalTexture {
        let usage: MTLTextureUsage = write ? .shaderWrite : .shaderRead
        let options = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        var texture: CVMetalTexture?
        let result = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, buffer, options, i == 0 ? .r8Unorm : .rg8Unorm,
            CVPixelBufferGetWidthOfPlane(buffer, i), CVPixelBufferGetHeightOfPlane(buffer, i), i, &texture
        )
        guard result == kCVReturnSuccess, let texture else { throw Failure.buffer }
        return texture
    }

    func process(_ source: CVPixelBuffer, into destination: CVPixelBuffer, time: CMTime) throws {
        guard CVPixelBufferGetWidth(source) == 1280, CVPixelBufferGetHeight(source) == 720,
              CVPixelBufferGetWidth(destination) == 1920, CVPixelBufferGetHeight(destination) == 1080,
              CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPixelFormatType(destination) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        else { throw Failure.buffer }
        let views = try [plane(source, 0, false), plane(source, 1, false),
                         plane(destination, 0, true), plane(destination, 1, true)]
        try withExtendedLifetime(views) {
            guard let cmd = queue.makeCommandBuffer(), let encoder = cmd.makeComputeCommandEncoder() else {
                throw Failure.render
            }
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(model, offset: 0, index: 0)
            for (index, view) in views.enumerated() {
                guard let texture = CVMetalTextureGetTexture(view) else {
                    encoder.endEncoding()
                    throw Failure.buffer
                }
                encoder.setTexture(texture, index: index)
            }
            encoder.dispatchThreads(MTLSize(width: 640, height: 360, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
            encoder.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            guard cmd.status == .completed else { throw Failure.render }
        }
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey, kCVImageBufferYCbCrMatrixKey] {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
            }
        }
    }

    func stop() { CVMetalTextureCacheFlush(cache, 0) }

    private static let kernel = """
    #include <metal_stdlib>
    using namespace metal;
    kernel void reconstruct(texture2d<half, access::sample> y [[texture(0)]],
                            texture2d<half, access::sample> uv [[texture(1)]],
                            texture2d<half, access::write> outY [[texture(2)]],
                            texture2d<half, access::write> outUV [[texture(3)]],
                            constant half4 *w [[buffer(0)]],
                            uint2 t [[thread_position_in_grid]]) {
        constexpr sampler linearFilter(coord::pixel, address::clamp_to_edge, filter::linear);
        half4 r[4];
        int2 base = int2(t) * 2 - 1;
        for (int j=0;j<4;j++) {
            for (int i=0;i<4;i++) {
                uint2 p = uint2(clamp(base+int2(i,j), int2(0), int2(1279,719)));
                r[j][i] = y.read(p).x;
            }
        }
        half mean = (r[1].y+r[1].z+r[2].y+r[2].z) * 0.25h;
        half4 f[4];
        for (int i=0;i<4;i++) f[i]=r[i]-mean;
        half4 h[6];
        for (int i=0;i<24;i++) {
            int k = i*4;
            half v = dot(f[0],w[k])+dot(f[1],w[k+1])+dot(f[2],w[k+2])+dot(f[3],w[k+3]);
            h[i/4][i%4] = max(v,0.0h);
        }
        for (int i=0;i<9;i++) {
            uint2 dst = t*3+uint2(i%3,i/3);
            float2 point = (float2(dst)+0.5f)*(2.0f/3.0f);
            half b = y.sample(linearFilter,point).x;
            half s = 0.0h;
            for (int j=0;j<6;j++) s += dot(h[j],w[96+i*6+j]);
            int ix=i%3, iy=i/3;
            half4 near = half4(r[iy][ix],r[iy][ix+1],r[iy+1][ix],r[iy+1][ix+1]);
            half lo = min(min(near.x,near.y),min(near.z,near.w));
            half hi = max(max(near.x,near.y),max(near.z,near.w));
            // Bound the residual and allow at most two luma levels beyond the local range.
            half v = clamp(b + clamp(s,-0.045h,0.045h), lo-0.0078h, hi+0.0078h);
            outY.write(half4(clamp(v,16.0h/255.0h,235.0h/255.0h)),dst);
            if (t.x < 320 && t.y < 180) {
                outUV.write(uv.sample(linearFilter,point),dst);
            }
        }
    }
    """
}

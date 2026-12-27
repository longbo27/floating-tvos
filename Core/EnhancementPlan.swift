import Foundation

/// Choices are mutually exclusive. Never send already-upscaled frames through a second pass.
struct EnhancementPlan: Equatable, Sendable {
    enum Engine: String, Sendable { case videoToolbox, neuralGPU, metalFX }
    let engine: Engine
    let width, height: Int
    let factor: Float
    let fps: Float
    var outputWidth: Int { Int(Float(width) * factor) }
    var outputHeight: Int { Int(Float(height) * factor) }

    /// Only the 3:2 landscape model has been trained. Never resize the source to fit it.
    var neuralFallback: Self? {
        guard engine == .videoToolbox, width == 1280, height == 720, factor == 1.5, fps <= 30.1 else {
            return nil
        }
        return Self(engine: .neuralGPU, width: width, height: height, factor: factor, fps: fps)
    }

    static func select(width: Int, height: Int, fps: Float, sdr: Bool,
                       supported: [Float], spatial: Bool) -> Self? {
        guard sdr, fps > 0, fps <= 60.1, width > 0, height > 0,
              width <= 1920, height <= 1920, width.isMultiple(of: 2), height.isMultiple(of: 2) else { return nil }
        if width == 1920 && height == 1080 && spatial && fps <= 30.1 {
            return Self(engine: .metalFX, width: width, height: height, factor: 2, fps: fps)
        }
        guard max(width,height) <= 1280, min(width,height) <= 720 else { return nil }
        for factor: Float in [2, 1.5] where supported.contains(factor) {
            let plan = Self(engine: .videoToolbox, width: width, height: height, factor: factor, fps: fps)
            if max(plan.outputWidth, plan.outputHeight) <= 1920, min(plan.outputWidth, plan.outputHeight) <= 1080,
               plan.outputWidth.isMultiple(of: 2), plan.outputHeight.isMultiple(of: 2) { return plan }
        }
        return nil
    }
}

struct FrameBudget {
    let fps: Float
    private var frames = 0
    private var time = 0.0
    private var misses = 0
    private var slowWindows = 0

    init(fps: Float) { self.fps = fps }

    /// Ignore isolated cold starts. Leave room for AVKit, captions and color conversion.
    mutating func shouldStop(milliseconds: Double) -> Bool {
        let budget = 1000 / Double(fps)
        frames += 1
        time += milliseconds
        if milliseconds > budget { misses += 1 }
        guard frames >= Int(fps.rounded(.up)) else { return false }
        let overloaded = time / Double(frames) > budget * 0.90 || misses * 4 >= frames
        slowWindows = overloaded ? slowWindows + 1 : 0
        frames = 0
        time = 0
        misses = 0
        return slowWindows >= 2
    }
}

import XCTest
@testable import BiliCore

final class EnhancementPlanTests: XCTestCase {
    func testUseOnlyReportedFactorsAndDoNotChain() throws {
        let plan = try XCTUnwrap(EnhancementPlan.select(width: 1280, height: 720, fps: 29.97, sdr: true,
                                                       supported: [1.5], spatial: true))
        XCTAssertEqual(plan.engine, .videoToolbox)
        XCTAssertEqual(plan.outputWidth, 1920)
        XCTAssertEqual(plan.outputHeight, 1080)
        XCTAssertEqual(plan.neuralFallback?.engine, .neuralGPU)
        XCTAssertEqual(plan.neuralFallback?.outputWidth, 1920)
        XCTAssertNil(plan.neuralFallback?.neuralFallback)
        XCTAssertNil(EnhancementPlan.select(width: 1280, height: 720, fps: 30, sdr: true, supported: [], spatial: true))
        XCTAssertEqual(EnhancementPlan.select(width: 960, height: 540, fps: 25, sdr: true,
                                              supported: [1.5, 2], spatial: false)?.factor, 2)
    }

    func testNeuralFallbackRejectsOtherLayoutsAndHighFrameRates() {
        for (w, h, fps) in [(720,1280,30), (1280,720,60), (960,540,30), (1920,1080,24)] {
            let plan = EnhancementPlan.select(width:w, height:h, fps:Float(fps), sdr:true,
                                              supported:[1.5], spatial:true)
            XCTAssertNotNil(plan)
            XCTAssertNil(plan?.neuralFallback)
        }
    }

    func testProtectHDRNative4KAndHeavyContent() {
        func spatial(_ w: Int, _ h: Int, _ rate: Float, sdr: Bool = true) -> EnhancementPlan? {
            EnhancementPlan.select(width: w, height: h, fps: rate, sdr: sdr, supported: [2], spatial: true)
        }
        XCTAssertEqual(spatial(1920, 1080, 30)?.engine, .metalFX)
        XCTAssertNil(spatial(1920, 1080, 60))
        XCTAssertNil(spatial(1280, 720, 24, sdr: false))
        XCTAssertNil(spatial(3840, 2160, 30))
        XCTAssertNil(spatial(1280, 720, .nan))
        XCTAssertNil(spatial(1279, 720, 30))
        XCTAssertNil(spatial(1920, 1080, 30, sdr: false))
    }

    func testSustainedPressureAndColdStart() {
        var clock = FrameBudget(fps: 30)
        XCTAssertFalse(clock.shouldStop(milliseconds: 100))
        for _ in 1..<30 { XCTAssertFalse(clock.shouldStop(milliseconds: 5)) }
        for _ in 0..<30 { XCTAssertFalse(clock.shouldStop(milliseconds: 36)) }
        for _ in 0..<30 { XCTAssertFalse(clock.shouldStop(milliseconds: 5)) }
        for _ in 0..<59 { XCTAssertFalse(clock.shouldStop(milliseconds: 42)) }
        XCTAssertTrue(clock.shouldStop(milliseconds: 42))
    }
}

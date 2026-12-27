import XCTest
@testable import BiliCore

final class FrameMetricsTests: XCTestCase {
    func testBilinearReferenceUsesPixelCentersWithPaddedStrides() throws {
        // A horizontal ramp doubled with clamped endpoints. Extra bytes are row padding.
        try withRows([16, 80, 144, 255, 255], width: 3, height: 3) { source in
            try withRows([16, 32, 64, 96, 128, 144, 0, 0], width: 6, height: 6) { enhanced in
                let m = FrameMetrics.measure(source: source, enhanced: enhanced)
                XCTAssertEqual(m.samples, 16)
                XCTAssertEqual(m.edgeSamples, 16)
                XCTAssertEqual(m.edgeGainPercent, 0)
                XCTAssertEqual(m.detailBaseline, m.detailEnhanced)
                XCTAssertEqual(m.meanAbsoluteDifference, 0)
                XCTAssertEqual(m.bias, 0)
                XCTAssertEqual(m.peakOvershoot, 0)
                XCTAssertNil(FrameMetrics.centerCrop(source: source, enhanced: enhanced))
            }
        }
    }

    func testStrongerStepSeparatesSharpnessFromOvershoot() throws {
        try withRows([80, 80, 90, 128, 166, 176, 176], width: 7, height: 5) { source in
            try withRows([72, 72, 80, 128, 176, 184, 184], width: 7, height: 5) { enhanced in
                let m = FrameMetrics.measure(source: source, enhanced: enhanced)
                XCTAssertEqual(m.edgeSamples, 15)
                XCTAssertEqual(m.edgeGainPercent, 100.0 / 6, accuracy: 0.001)
                XCTAssertGreaterThan(m.detailEnhanced, m.detailBaseline)
                XCTAssertEqual(m.bias, 0)
                XCTAssertEqual(m.meanAbsoluteDifference, 7.2, accuracy: 0.001)
                XCTAssertEqual(m.overshootPercent, 40)
                XCTAssertEqual(m.peakOvershoot, 8)
            }
        }
    }

    func testSmallBrightnessShiftDoesNotBecomeAnEdgeOrHalo() throws {
        try withRows([100, 100, 100], width: 3, height: 3) { source in
            try withRows([102, 102, 102], width: 3, height: 3) { enhanced in
                let m = FrameMetrics.measure(source: source, enhanced: enhanced)
                XCTAssertEqual(m.edgeSamples, 0)
                XCTAssertEqual(m.edgeGainPercent, 0)
                XCTAssertEqual(m.bias, 2)
                XCTAssertEqual(m.overshootPercent, 0)
            }
        }
    }

    func testCropIsCenterOnlyAndEachHalfUsesTheSameVideoRange() throws {
        let black = [UInt8](repeating: 16, count: 256)
        let white = [UInt8](repeating: 235, count: 256)
        let border = [UInt8](repeating: 127, count: 128)
        try withRows(border + black + border, width: 512, height: 320) { source in
            try withRows(border + white + border, width: 512, height: 320) { enhanced in
                let m = FrameMetrics.measure(source: source, enhanced: enhanced)
                XCTAssertEqual(m.samples, 151 * 89)
                let crop = try XCTUnwrap(FrameMetrics.centerCrop(source: source, enhanced: enhanced))
                XCTAssertEqual(crop.count, 512 * 160)
                for row in 0..<160 {
                    let start = row * 512
                    XCTAssertTrue(crop[start..<(start + 256)].allSatisfy { $0 == 0 })
                    XCTAssertTrue(crop[(start + 256)..<(start + 512)].allSatisfy { $0 == 255 })
                }
            }
        }
    }

    func testRejectsIncompleteOrOverlappingRows() {
        [UInt8](repeating: 0, count: 9).withUnsafeBufferPointer { bytes in
            XCTAssertNil(FrameMetrics.Plane(bytes, width: 3, height: 3, stride: 2))
            XCTAssertNil(FrameMetrics.Plane(bytes, width: 3, height: 3, stride: 4))
        }
    }

    private func withRows(_ row: [UInt8], width: Int, height: Int,
                          _ body: (FrameMetrics.Plane) throws -> Void) throws {
        let image = Array(repeating: row, count: height).flatMap { $0 }
        try image.withUnsafeBufferPointer { bytes in
            try body(XCTUnwrap(FrameMetrics.Plane(bytes, width: width, height: height, stride: row.count)))
        }
    }
}

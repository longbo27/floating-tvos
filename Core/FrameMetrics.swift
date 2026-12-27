/// Same-frame luma measurements. All values use 8-bit Y' code units (nominal video range 16...235).
/// This measures filtering strength and artifacts, not the accuracy of reconstructed detail.
struct FrameMetrics {
    let samples, edgeSamples: Int
    let edgeBaseline, edgeEnhanced, detailBaseline, detailEnhanced: Double
    let bias, meanAbsoluteDifference, overshootPercent: Double
    let peakOvershoot: Int
    var edgeGainPercent: Double {
        edgeBaseline > 0 ? 100 * (edgeEnhanced / edgeBaseline - 1) : 0
    }

    /// A borrowed view. Keep the backing pixel buffer locked throughout measurement.
    struct Plane {
        let width, height: Int
        private let bytes: UnsafeBufferPointer<UInt8>
        private let stride: Int

        init?(_ bytes: UnsafeBufferPointer<UInt8>, width: Int, height: Int, stride: Int) {
            guard width >= 3, height >= 3, stride >= width, bytes.count / stride >= height else { return nil }
            self.bytes = bytes
            self.width = width
            self.height = height
            self.stride = stride
        }

        subscript(_ x: Int, _ y: Int) -> Int { Int(bytes[y * stride + x]) }

        /// Bilinear texture sampling at pixel centers, clamped at image boundaries.
        fileprivate func bilinear(_ x: Double, _ y: Double) -> Int {
            let sx = min(max(x, 0), Double(width - 1))
            let sy = min(max(y, 0), Double(height - 1))
            let left = Int(sx), right = min(left + 1, width - 1)
            let top = Int(sy), bottom = min(top + 1, height - 1)
            let fx = sx - Double(left), fy = sy - Double(top)
            let a = Double(self[left, top]) * (1 - fx) + Double(self[right, top]) * fx
            let b = Double(self[left, bottom]) * (1 - fx) + Double(self[right, bottom]) * fx
            return Int((a * (1 - fy) + b * fy).rounded(.toNearestOrEven))
        }

        fileprivate func overshoot(_ value: Int, around x: Int, _ y: Int) -> Int {
            var low = 255, high = 0
            for row in max(0, y - 1)...min(y + 1, height - 1) {
                for col in max(0, x - 1)...min(x + 1, width - 1) {
                    let code = self[col, row]
                    low = min(low, code)
                    high = max(high, code)
                }
            }
            return max(0, low - value, value - high)
        }
    }

    /// At most 13,439 sites per frame. Sample in output coordinates so both filters are
    /// compared at identical spatial frequencies, without allocating an upscaled reference.
    static func measure(source: Plane, enhanced: Plane) -> Self {
        let nx = min(151, enhanced.width - 2), ny = min(89, enhanced.height - 2)
        let dx = Double(source.width) / Double(enhanced.width)
        let dy = Double(source.height) / Double(enhanced.height)
        var sum = 0, absolute = 0, halos = 0, peak = 0
        var edges = 0, edgeB = 0, edgeE = 0, detailB = 0, detailE = 0
        for j in 0..<ny {
            let y = 1 + (2 * j + 1) * (enhanced.height - 2) / (2 * ny)
            let sy = (Double(y) + 0.5) * dy - 0.5
            for i in 0..<nx {
                let x = 1 + (2 * i + 1) * (enhanced.width - 2) / (2 * nx)
                let sx = (Double(x) + 0.5) * dx - 0.5
                let b = source.bilinear(sx, sy), e = enhanced[x, y]
                let bl = source.bilinear(sx - dx, sy), br = source.bilinear(sx + dx, sy)
                let bu = source.bilinear(sx, sy - dy), bd = source.bilinear(sx, sy + dy)
                let el = enhanced[x - 1, y], er = enhanced[x + 1, y]
                let eu = enhanced[x, y - 1], ed = enhanced[x, y + 1]
                // Select edges from the reference only. Noise introduced in a flat area cannot
                // qualify it as an edge. Detail is the absolute residual from four neighbors.
                let gradient = abs(br - bl) + abs(bd - bu)
                if gradient >= 8 {
                    edges += 1
                    edgeB += gradient
                    edgeE += abs(er - el) + abs(ed - eu)
                }
                detailB += abs(4 * b - bl - br - bu - bd)
                detailE += abs(4 * e - el - er - eu - ed)
                sum += e - b
                absolute += abs(e - b)
                let excess = source.overshoot(e, around: Int(sx.rounded()), Int(sy.rounded()))
                peak = max(peak, excess)
                if excess > 2 { halos += 1 }
            }
        }
        let n = Double(nx * ny), edgeDivisor = Double(2 * max(1, edges))
        return Self(samples: nx * ny, edgeSamples: edges,
                    edgeBaseline: Double(edgeB) / edgeDivisor, edgeEnhanced: Double(edgeE) / edgeDivisor,
                    detailBaseline: Double(detailB) / (4 * n), detailEnhanced: Double(detailE) / (4 * n),
                    bias: Double(sum) / n, meanAbsoluteDifference: Double(absolute) / n,
                    overshootPercent: 100 * Double(halos) / n, peakOvershoot: peak)
    }

    static let cropWidth = 256, cropHeight = 160

    /// Fixed-size grayscale crop only. Apply the same display-range conversion to both halves.
    static func centerCrop(source: Plane, enhanced: Plane) -> [UInt8]? {
        guard enhanced.width >= 2 * cropWidth, enhanced.height >= 2 * cropHeight,
              source.width >= 4, source.height >= 4 else { return nil }
        let x0 = (enhanced.width - cropWidth) / 2, y0 = (enhanced.height - cropHeight) / 2
        let dx = Double(source.width) / Double(enhanced.width)
        let dy = Double(source.height) / Double(enhanced.height)
        var pixels = [UInt8](repeating: 0, count: 2 * cropWidth * cropHeight)
        func gray(_ code: Int) -> UInt8 { UInt8(clamping: ((code - 16) * 255 + 109) / 219) }
        for row in 0..<cropHeight {
            let y = y0 + row, sy = (Double(y) + 0.5) * dy - 0.5
            for col in 0..<cropWidth {
                let x = x0 + col, sx = (Double(x) + 0.5) * dx - 0.5
                let index = row * 2 * cropWidth + col
                pixels[index] = gray(source.bilinear(sx, sy))
                pixels[index + cropWidth] = gray(enhanced[x, y])
            }
        }
        return pixels
    }
}

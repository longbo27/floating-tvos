import CoreText
import UIKit

/// A serial worker bounds the number of scratch buffers. An expired caption cancels its queued job.
actor CommentInk {
    static let shared = CommentInk()

    struct Line: Sendable {
        let text: String
        let points: CGFloat
        let bold: Bool
        let outline: Bool
        let projection: Bool
        let rgb: Int
        let scale: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    func draw(_ style: Line) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let px = style.scale
            let w = Int((style.width * px).rounded())
            let h = Int((style.height * px).rounded())
            guard w > 0, h > 0, w <= 8192, h <= 768,
                  let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            // Work in output pixels. The display grid and the video stream can have different sizes.
            let size = (style.points * px).rounded()
            let font = UIFont.systemFont(ofSize: size, weight: style.bold ? .bold : .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
            ]
            let original = CTLineCreateWithAttributedString(NSAttributedString(string: style.text, attributes: attrs))
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            let outer = max(1, (size * (style.projection ? 0.052 : 0.032)).rounded())
            let limit = Double(w) - 2 * (outer + 2)
            let line = CTLineCreateTruncatedLine(original, max(1, limit), .end, ellipsis) ?? original
            var above: CGFloat = 0
            var below: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &above, &below, nil)
            let origin = CGPoint(x: ((Double(w) - width) / 2).rounded(),
                                 y: ((CGFloat(h) - above + below) / 2).rounded())
            context.textMatrix = .identity
            context.setShouldAntialias(true)
            context.setShouldSmoothFonts(false)
            context.setLineJoin(.round)
            if style.outline {
                context.textPosition = origin
                context.setTextDrawingMode(.stroke)
                context.setStrokeColor(gray: 0, alpha: 1)
                context.setLineWidth(outer * 2)
                CTLineDraw(line, context)
            }
            // Refill the whole glyph after the stroke so the outline never erodes thin CJK stems.
            context.textPosition = origin
            context.setTextDrawingMode(.fill)
            let color = style.projection ? 0xffffff : style.rgb
            context.setFillColor(red: CGFloat(color >> 16 & 255) / 255,
                                 green: CGFloat(color >> 8 & 255) / 255,
                                 blue: CGFloat(color & 255) / 255, alpha: 1)
            CTLineDraw(line, context)
            return context.makeImage()
        }
    }
}

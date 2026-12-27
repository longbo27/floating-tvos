// Run “swift Tools/MakeBrand.swift” from the repository root on macOS.
// Optional first argument: directory for a flattened preview of the app icon.
import AppKit
import ImageIO

let catalog = URL(fileURLWithPath: "App/Assets.xcassets", isDirectory: true)
let brand = catalog.appendingPathComponent("AppIcon.brandassets")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ rgb: Int, _ alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((rgb >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: channels + [alpha])!
}

func gradient(_ colors: CGColor...) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}

func manifest(_ directory: URL, _ values: [String: Any] = [:]) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var contents = values
    contents["info"] = ["author": "xcode", "version": 1]
    let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    try (json + Data([10])).write(to: directory.appendingPathComponent("Contents.json"))
}

func export(_ url: URL, _ width: Int, _ height: Int, alpha: Bool, draw: (CGContext) -> Void) throws {
    let format: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: space, bitmapInfo: format.rawValue)!
    draw(ctx)
    let type = url.pathExtension == "jpg" ? "public.jpeg" : "public.png"
    guard let writer = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil),
          let image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.93] as CFDictionary)
    guard CGImageDestinationFinalize(writer) else { throw CocoaError(.fileWriteUnknown) }
}

// Coordinates in a 300 × 200 box, with positive Y pointing upwards.
func mark(_ ctx: CGContext, layer: String? = nil) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    if layer == nil || layer == "Trails" {
        ctx.setLineCap(.round)
        ctx.setLineWidth(30)
        ctx.setStrokeColor(color(0x35C4C8))
        ctx.strokeLineSegments(between: [CGPoint(x: 17, y: 65), CGPoint(x: 34, y: 135)])
        ctx.setStrokeColor(color(0x57EACF))
        ctx.strokeLineSegments(between: [CGPoint(x: 65, y: 42), CGPoint(x: 93, y: 158)])
    }
    if layer == nil || layer == "Play" {
        // Rounded corners with a constant radius along all three edges.
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 118, y: 23), CGPoint(x: 155, y: 177), CGPoint(x: 277, y: 100)])
        path.closeSubpath()
        let outline = path.copy(strokingWithWidth: 42, lineCap: .round, lineJoin: .round, miterLimit: 1)
        ctx.addPath(outline)
        ctx.addPath(path)
        ctx.clip()
        ctx.drawLinearGradient(gradient(color(0xA5FFE4), color(0x65F4D0), color(0x38DECA)),
                               start: CGPoint(x: 144, y: 200), end: CGPoint(x: 223, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
}

func background(_ ctx: CGContext, width: CGFloat, height: CGFloat) {
    ctx.drawLinearGradient(gradient(color(0x122D44), color(0x081628), color(0x040A19)),
                           start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
    let point = CGPoint(x: width * 0.68, y: -height * 0.26)
    ctx.drawRadialGradient(gradient(color(0x098D94, 0.42), color(0x098D94, 0)),
                           startCenter: point, startRadius: 0, endCenter: point, endRadius: height, options: [])
}

func icon(_ ctx: CGContext, layer: String? = nil) {
    if layer == nil || layer == "Background" { background(ctx, width: 400, height: 240) }
    ctx.translateBy(x: 103, y: 55)
    ctx.scaleBy(x: 0.65, y: 0.65)
    mark(ctx, layer: layer)
}

func shelf(_ ctx: CGContext, width: CGFloat) {
    background(ctx, width: width, height: 720)
    ctx.saveGState()
    // Thin curves fade at the center of the banner, behind the wordmark.
    for i in 0...48 {
        let t = CGFloat(i) / 48
        ctx.move(to: CGPoint(x: width * -0.1, y: 660 - 720 * t))
        ctx.addCurve(to: CGPoint(x: width * 1.1, y: 740 - 570 * t),
                     control1: CGPoint(x: width * 0.30, y: 180 + t * 670),
                     control2: CGPoint(x: width * 0.69, y: -300 + t * 360))
    }
    ctx.setLineWidth(1.15)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient(color(0x5EFFED, 0.32), color(0x67DFFF, 0.05), color(0x50BFFF, 0),
                                    color(0x62E5FF, 0.06), color(0x65F4D0, 0.35)),
                           start: .zero, end: CGPoint(x: width, y: 0), options: [])
    ctx.restoreGState()

    ctx.translateBy(x: width / 2 - 247, y: 285)
    ctx.saveGState()
    ctx.scaleBy(x: 0.75, y: 0.75)
    mark(ctx)
    ctx.restoreGState()
    let title = NSAttributedString(string: "浮映", attributes: [
        .font: NSFont(name: "PingFangSC-Semibold", size: 116)!,
        .foregroundColor: NSColor.white,
        .kern: 6
    ])
    let line = CTLineCreateWithAttributedString(title)
    let bounds = CTLineGetImageBounds(line, ctx)
    ctx.textPosition = CGPoint(x: 260 - bounds.minX, y: 75 - bounds.midY)
    CTLineDraw(line, ctx)
}

func images(_ directory: URL, width: Int, height: Int, alpha: Bool, scales: [Int] = [1, 2], ext: String = "png",
            draw: (CGContext) -> Void) throws {
    let slots = scales.map { ["idiom": "tv", "scale": "\($0)x", "filename": "image@\($0)x.\(ext)"] }
    try manifest(directory, ["images": slots])
    for scale in scales {
        let path = directory.appendingPathComponent("image@\(scale)x.\(ext)")
        try export(path, width * scale, height * scale, alpha: alpha) { ctx in
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            draw(ctx)
        }
    }
}

try manifest(catalog)
try manifest(brand, ["assets": [
    ["size": "400x240", "idiom": "tv", "filename": "Home.imagestack", "role": "primary-app-icon"],
    ["size": "1280x768", "idiom": "tv", "filename": "Store.imagestack", "role": "primary-app-icon"],
    ["size": "1920x720", "idiom": "tv", "filename": "Shelf.imageset", "role": "top-shelf-image"],
    ["size": "2320x720", "idiom": "tv", "filename": "ShelfWide.imageset", "role": "top-shelf-image-wide"]
]])
for (name, width, height, scales) in [("Home", 400, 240, [1, 2]), ("Store", 1280, 768, [1])] {
    let stack = brand.appendingPathComponent("\(name).imagestack")
    let layers = ["Play", "Trails", "Background"]
    try manifest(stack, ["layers": layers.map { ["filename": "\($0).imagestacklayer"] }])
    for layer in layers {
        let dir = stack.appendingPathComponent("\(layer).imagestacklayer")
        try manifest(dir)
        try images(dir.appendingPathComponent("Content.imageset"), width: width, height: height,
                   alpha: layer != "Background", scales: scales) { ctx in
            ctx.scaleBy(x: CGFloat(width) / 400, y: CGFloat(width) / 400)
            icon(ctx, layer: layer)
        }
    }
}

for (name, width) in [("Shelf", 1920), ("ShelfWide", 2320)] {
    try images(brand.appendingPathComponent("\(name).imageset"), width: width, height: 720, alpha: false, ext: "jpg") {
        shelf($0, width: CGFloat(width))
    }
}
try images(catalog.appendingPathComponent("BrandMark.imageset"), width: 150, height: 100, alpha: true) {
    $0.scaleBy(x: 0.5, y: 0.5)
    mark($0)
}
if let directory = CommandLine.arguments.dropFirst().first {
    let url = URL(fileURLWithPath: directory).appendingPathComponent("AppIcon.png")
    try export(url, 800, 480, alpha: false) {
        $0.scaleBy(x: 2, y: 2)
        icon($0)
    }
}

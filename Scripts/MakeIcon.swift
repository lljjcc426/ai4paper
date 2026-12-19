import AppKit

// Build the same folded-page mark at Dock and toolbar resolutions.
func png(_ pixels: Int, tile: Bool) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let scale = CGFloat(pixels) / (tile ? 1024 : 760)
    cg.scaleBy(x: scale, y: scale)
    if tile {
        let frame = NSBezierPath(roundedRect: NSRect(x: 76, y: 80, width: 872, height: 872), xRadius: 201, yRadius: 201)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -13 * scale), blur: 24 * scale,
                     color: NSColor.black.withAlphaComponent(0.23).cgColor)
        NSColor.white.setFill()
        frame.fill()
        cg.restoreGState()
        NSGradient(starting: .white, ending: NSColor(calibratedRed: 0.91, green: 0.93, blue: 1, alpha: 1))!.draw(in: frame, angle: -90)
    } else {
        cg.translateBy(x: -132, y: -132)
    }
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }
    func page(_ points: [CGPoint], from: NSColor, to: NSColor) {
        let p = NSBezierPath()
        p.move(to: points[0])
        points.dropFirst().forEach { p.line(to: $0) }
        p.close()
        p.lineWidth = 46
        p.lineJoinStyle = .round
        let thick = p.cgPath.copy(strokingWithWidth: 46, lineCap: .round, lineJoin: .round, miterLimit: 1)
        let shape = NSBezierPath(cgPath: thick)
        let gradient = NSGradient(starting: from, ending: to)!
        cg.saveGState()
        cg.addPath(shape.cgPath)
        cg.addPath(p.cgPath)
        cg.clip()
        gradient.draw(in: shape.bounds, angle: -65)
        cg.restoreGState()
    }
    page([.init(x:206,y:664),.init(x:487,y:537),.init(x:487,y:221),.init(x:206,y:351)],from:color(100,193,255),to:color(61,97,230))
    page([.init(x:302,y:802),.init(x:586,y:663),.init(x:586,y:348),.init(x:302,y:486)],from:color(111,114,255),to:color(46,45,165))
    page([.init(x:487,y:221),.init(x:487,y:537),.init(x:803,y:684),.init(x:803,y:365)],from:color(113,184,255),to:color(73,61,222))
    let star = NSBezierPath()
    star.move(to: CGPoint(x:656,y:550))
    for (end,control) in [(CGPoint(x:756,y:450), CGPoint(x:668,y:465)),(CGPoint(x:656,y:350),CGPoint(x:668,y:435)),(CGPoint(x:556,y:450),CGPoint(x:644,y:435)),(CGPoint(x:656,y:550),CGPoint(x:644,y:465))] {
        star.curve(to:end, controlPoint1:control, controlPoint2:control)
    }
    NSColor.white.setFill()
    star.fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}
let dir = URL(fileURLWithPath: ".build/AppIcon.iconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for factor in 1...2 {
        let suffix = factor == 1 ? "" : "@2x"
        try png(size * factor, tile: true).write(to: dir.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
try png(256, tile: false).write(to: URL(fileURLWithPath: "Resources/Mark.png"))

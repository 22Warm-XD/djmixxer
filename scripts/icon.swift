// Рисует иконку: две стеклянные капли, оранжевая и бирюзовая, сливаются на графите.
import AppKit
let out = URL(filePath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = size * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let c = NSGraphicsContext.current!.cgContext, s = CGFloat(px)
    let box = CGRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    c.addPath(CGPath(roundedRect: box, cornerWidth: s * 0.18, cornerHeight: s * 0.18, transform: nil)); c.clip()
    let rgb = CGColorSpaceCreateDeviceRGB()
    func grad(_ a: [CGFloat], _ b: [CGFloat], _ p: CGPoint, _ q: CGPoint) {
        c.drawLinearGradient(CGGradient(colorSpace: rgb, colorComponents: a + b, locations: [0, 1], count: 2)!, start: p, end: q, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    grad([0.24, 0.25, 0.28, 1], [0.07, 0.075, 0.09, 1], .init(x: 0, y: s * 0.9), .init(x: 0, y: s * 0.1))
    let r = s * 0.2
    for (x, a, b) in [(s * 0.385, [1.0, 0.72, 0.45, 1.0], [0.95, 0.42, 0.24, 1.0]), (s * 0.615, [0.62, 0.95, 0.88, 0.86], [0.2, 0.66, 0.66, 0.86])] {
        c.saveGState()
        c.addEllipse(in: CGRect(x: x - r, y: s / 2 - r, width: r * 2, height: r * 2)); c.clip()
        grad(a.map { CGFloat($0) }, b.map { CGFloat($0) }, .init(x: 0, y: s / 2 + r), .init(x: 0, y: s / 2 - r))
        c.restoreGState()
    }
    // Там, где капли пересеклись, волна.
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    for (i, h) in [0.07, 0.15, 0.09].enumerated() {
        let w = s * 0.022, x = s / 2 + CGFloat(i - 1) * s * 0.042 - w / 2
        c.addPath(CGPath(roundedRect: CGRect(x: x, y: s / 2 - s * h / 2, width: w, height: s * h), cornerWidth: w / 2, cornerHeight: w / 2, transform: nil))
    }
    c.fillPath()
    try rep.representation(using: .png, properties: [:])!.write(to: out.appending(path: "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
}

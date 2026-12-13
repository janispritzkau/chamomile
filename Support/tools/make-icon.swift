// Renders the app icon into an .iconset directory: swift make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.025
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.white.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.47, blue: 0.96, alpha: 1),
                        NSColor(calibratedRed: 0.10, green: 0.27, blue: 0.70, alpha: 1)])!.draw(in: path, angle: -90)
    // Page stack
    let page = NSRect(x: rect.minX + rect.width * 0.24, y: rect.minY + rect.height * 0.2,
                      width: rect.width * 0.52, height: rect.height * 0.6)
    for i in (0..<3).reversed() {
        let off = CGFloat(i) * rect.width * 0.025
        let p = NSBezierPath(roundedRect: page.offsetBy(dx: off, dy: -off), xRadius: rect.width * 0.035, yRadius: rect.width * 0.035)
        NSColor.white.withAlphaComponent(i == 0 ? 1 : 0.55 - CGFloat(i) * 0.12).setFill()
        p.fill()
    }
    // Text lines
    NSColor(calibratedRed: 0.10, green: 0.27, blue: 0.70, alpha: 0.85).setFill()
    let lw = page.width * 0.64
    for (i, f) in [1.0, 0.8, 0.9, 0.55].enumerated() {
        let y = page.maxY - page.height * (0.22 + CGFloat(i) * 0.15)
        NSBezierPath(roundedRect: NSRect(x: page.minX + page.width * 0.18, y: y, width: lw * f, height: page.height * 0.055),
                     xRadius: page.height * 0.03, yRadius: page.height * 0.03).fill()
    }
    // "?" badge
    let r = rect.width * 0.17
    let c = NSPoint(x: page.maxX - r * 0.2, y: page.minY + r * 0.35)
    let badge = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
    NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.10, alpha: 1).setFill()
    badge.fill()
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: r * 1.35, weight: .heavy), .foregroundColor: NSColor.white]
    let q = NSAttributedString(string: "?", attributes: attrs)
    let qs = q.size()
    q.draw(at: NSPoint(x: c.x - qs.width / 2, y: c.y - qs.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}

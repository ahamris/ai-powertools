// Draws the app icon: a sheet of glass with coloured index tabs. Usage: icon <folder.iconset>
import AppKit
let out = CommandLine.arguments[1]
func character(_ px: Int) -> Data {
    let b = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    let slot = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.24, blue: 0.36, alpha: 1), NSColor(srgbRed: 0.07, green: 0.09, blue: 0.16, alpha: 1)])!.draw(in: slot, angle: -90)
    let k: [(CGFloat, CGFloat, CGFloat)] = [(0.36, 0.44, 0.96), (0.93, 0.30, 0.34), (0.98, 0.52, 0.16), (0.93, 0.70, 0.12), (0.06, 0.66, 0.68)]
    for (i, c) in k.enumerated() {
        let r = NSBezierPath(roundedRect: NSRect(x: 570, y: 690 - CGFloat(i) * 112, width: 230, height: 98), xRadius: 34, yRadius: 34)
        NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1).setFill(); r.fill()
    }
    let s = NSShadow(); s.shadowColor = NSColor.black.withAlphaComponent(0.4); s.shadowBlurRadius = 30; s.shadowOffset = NSSize(width: 0, height: -10); s.set()
    let sheet = NSBezierPath(roundedRect: NSRect(x: 220, y: 210, width: 470, height: 604), xRadius: 62, yRadius: 62)
    NSColor(white: 0.97, alpha: 1).setFill(); sheet.fill(); NSShadow().set()
    for (i, w) in [CGFloat(300), 230, 270].enumerated() { NSColor(srgbRed: 0.20, green: 0.24, blue: 0.36, alpha: i == 0 ? 0.85 : 0.3).setFill(); NSBezierPath(roundedRect: NSRect(x: 290, y: 670 - CGFloat(i) * 96, width: w, height: 40), xRadius: 20, yRadius: 20).fill() }
    NSGraphicsContext.restoreGraphicsState(); return b.representation(using: .png, properties: [:])!
}
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] { try character(n).write(to: URL(fileURLWithPath: "\(out)/icon_\(n)x\(n).png")); try character(n * 2).write(to: URL(fileURLWithPath: "\(out)/icon_\(n)x\(n)@2x.png")) }

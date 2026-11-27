// Renders Resources/AppIcon.icns procedurally (two koi circling in turquoise water).
// Usage: swift scripts/make-icon.swift [out.icns]   (default build/AppIcon.icns)
import AppKit

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824pt rounded square centered in 1024.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(shape); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape); ctx.clip()

    let water = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [NSColor(calibratedRed: 0.36, green: 0.86, blue: 0.90, alpha: 1).cgColor,
                                    NSColor(calibratedRed: 0.05, green: 0.47, blue: 0.62, alpha: 1).cgColor] as CFArray,
                           locations: [0, 1])!
    ctx.drawRadialGradient(water, startCenter: CGPoint(x: 430, y: 640), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 512), endRadius: 600, options: [.drawsAfterEndLocation])

    // Caustic lines.
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(7); ctx.setLineCap(.round)
    var seed: UInt64 = 7
    func rnd() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
    for _ in 0..<26 {
        let p = CGPoint(x: 100 + rnd() * 824, y: 100 + rnd() * 824)
        let path = CGMutablePath(); path.move(to: p)
        path.addQuadCurve(to: CGPoint(x: p.x + rnd() * 160 - 80, y: p.y + rnd() * 160 - 80),
                          control: CGPoint(x: p.x + rnd() * 120 - 60, y: p.y + rnd() * 120 - 60))
        ctx.addPath(path); ctx.strokePath()
    }

    // A koi: body along an arc around the center, tail fin at the end.
    func koi(angle: CGFloat, base: NSColor, spot: NSColor) {
        ctx.saveGState()
        ctx.translateBy(x: 512, y: 512); ctx.rotate(by: angle)
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 0, y: 250))                                  // head
        body.addCurve(to: CGPoint(x: 250, y: -30), control1: CGPoint(x: 205, y: 275), control2: CGPoint(x: 300, y: 120))
        body.addCurve(to: CGPoint(x: 150, y: -125), control1: CGPoint(x: 225, y: -95), control2: CGPoint(x: 185, y: -120))
        body.addCurve(to: CGPoint(x: 95, y: 105), control1: CGPoint(x: 145, y: -30), control2: CGPoint(x: 140, y: 55))
        body.addCurve(to: CGPoint(x: 0, y: 250), control1: CGPoint(x: 45, y: 150), control2: CGPoint(x: 0, y: 190))
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 14, height: -18), blur: 18, color: NSColor(calibratedRed: 0, green: 0.15, blue: 0.2, alpha: 0.45).cgColor)
        ctx.addPath(body); ctx.setFillColor(base.cgColor); ctx.fillPath()
        ctx.restoreGState()
        // Tail fin.
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 160, y: -110))
        tail.addCurve(to: CGPoint(x: 70, y: -230), control1: CGPoint(x: 140, y: -170), control2: CGPoint(x: 90, y: -200))
        tail.addCurve(to: CGPoint(x: 230, y: -200), control1: CGPoint(x: 130, y: -205), control2: CGPoint(x: 190, y: -230))
        tail.closeSubpath()
        ctx.addPath(tail); ctx.setFillColor(base.withAlphaComponent(0.75).cgColor); ctx.fillPath()
        // Pattern spots.
        ctx.addPath(body); ctx.clip()
        ctx.setFillColor(spot.cgColor)
        ctx.fillEllipse(in: CGRect(x: 30, y: 150, width: 120, height: 90))
        ctx.fillEllipse(in: CGRect(x: 150, y: 20, width: 110, height: 120))
        // Eyes.
        ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 52, y: 212, width: 20, height: 20))
        ctx.fillEllipse(in: CGRect(x: 110, y: 222, width: 20, height: 20))
        ctx.restoreGState()
    }
    koi(angle: 0, base: NSColor(calibratedRed: 0.98, green: 0.97, blue: 0.94, alpha: 1),
        spot: NSColor(calibratedRed: 0.90, green: 0.24, blue: 0.15, alpha: 1))
    koi(angle: .pi, base: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.16, alpha: 1),
        spot: NSColor(calibratedRed: 0.12, green: 0.11, blue: 0.13, alpha: 1))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try! render(512).representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("docs/images/icon.png"))
let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : root.appendingPathComponent("build/AppIcon.icns").path)
try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "wrote \(out.path)" : "iconutil failed")

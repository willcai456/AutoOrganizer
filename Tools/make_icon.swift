// Draws the app icon and writes Packaging/AppIcon.icns.
// Usage: swift Tools/make_icon.swift <output.icns>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Packaging/AppIcon.icns")

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)

    // Soft drop shadow, as on standard macOS icons.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = 28 * s
    shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    // Deep indigo → teal gradient body.
    NSGradient(colors: [NSColor(red: 0.16, green: 0.13, blue: 0.42, alpha: 1),
                        NSColor(red: 0.20, green: 0.36, blue: 0.80, alpha: 1),
                        NSColor(red: 0.12, green: 0.70, blue: 0.78, alpha: 1)])!
        .draw(in: shape, angle: 60)

    // Subtle top highlight.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.18), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: body.minX, y: body.midY, width: body.width, height: body.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Three stacked "library shelves": film cards sliding into place.
    func card(_ rect: NSRect, alpha: CGFloat) {
        let p = NSBezierPath(roundedRect: rect, xRadius: 34 * s, yRadius: 34 * s)
        NSColor.white.withAlphaComponent(alpha).setFill()
        p.fill()
    }
    card(NSRect(x: 300 * s, y: 610 * s, width: 424 * s, height: 70 * s), alpha: 0.35)
    card(NSRect(x: 260 * s, y: 520 * s, width: 504 * s, height: 70 * s), alpha: 0.55)

    // Front card: a film frame with sprocket holes and a play mark.
    let front = NSRect(x: 220 * s, y: 250 * s, width: 584 * s, height: 250 * s)
    let frontPath = NSBezierPath(roundedRect: front, xRadius: 40 * s, yRadius: 40 * s)
    NSGraphicsContext.saveGraphicsState()
    let cardShadow = NSShadow()
    cardShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    cardShadow.shadowBlurRadius = 18 * s
    cardShadow.shadowOffset = NSSize(width: 0, height: -8 * s)
    cardShadow.set()
    NSColor.white.setFill()
    frontPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    let hole = NSColor(red: 0.20, green: 0.36, blue: 0.80, alpha: 0.9)
    hole.setFill()
    for i in 0..<6 {
        let x = front.minX + 52 * s + CGFloat(i) * 88 * s
        NSBezierPath(roundedRect: NSRect(x: x, y: front.maxY - 50 * s, width: 44 * s, height: 26 * s), xRadius: 7 * s, yRadius: 7 * s).fill()
        NSBezierPath(roundedRect: NSRect(x: x, y: front.minY + 24 * s, width: 44 * s, height: 26 * s), xRadius: 7 * s, yRadius: 7 * s).fill()
    }
    let play = NSBezierPath()
    play.move(to: NSPoint(x: front.midX - 38 * s, y: front.midY - 48 * s))
    play.line(to: NSPoint(x: front.midX - 38 * s, y: front.midY + 48 * s))
    play.line(to: NSPoint(x: front.midX + 50 * s, y: front.midY))
    play.close()
    NSColor(red: 0.16, green: 0.13, blue: 0.42, alpha: 1).setFill()
    play.fill()

    // Sparkle: "organized automatically".
    func sparkle(center c: NSPoint, r: CGFloat) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: c.x, y: c.y + r))
        p.curve(to: NSPoint(x: c.x + r, y: c.y), controlPoint1: NSPoint(x: c.x + r * 0.12, y: c.y + r * 0.12), controlPoint2: NSPoint(x: c.x + r * 0.12, y: c.y + r * 0.12))
        p.curve(to: NSPoint(x: c.x, y: c.y - r), controlPoint1: NSPoint(x: c.x + r * 0.12, y: c.y - r * 0.12), controlPoint2: NSPoint(x: c.x + r * 0.12, y: c.y - r * 0.12))
        p.curve(to: NSPoint(x: c.x - r, y: c.y), controlPoint1: NSPoint(x: c.x - r * 0.12, y: c.y - r * 0.12), controlPoint2: NSPoint(x: c.x - r * 0.12, y: c.y - r * 0.12))
        p.curve(to: NSPoint(x: c.x, y: c.y + r), controlPoint1: NSPoint(x: c.x - r * 0.12, y: c.y + r * 0.12), controlPoint2: NSPoint(x: c.x - r * 0.12, y: c.y + r * 0.12))
        NSColor(red: 1.0, green: 0.84, blue: 0.35, alpha: 1).setFill()
        p.fill()
    }
    sparkle(center: NSPoint(x: 770 * s, y: 770 * s), r: 70 * s)
    sparkle(center: NSPoint(x: 680 * s, y: 830 * s), r: 32 * s)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let fm = FileManager.default
let iconset = fm.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = CGFloat(base * scale)
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try draw(size: px).representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
    }
}
try draw(size: 1024).representation(using: .png, properties: [:])!
    .write(to: output.deletingPathExtension().appendingPathExtension("png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try p.run(); p.waitUntilExit()
try? fm.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "Wrote \(output.path)" : "iconutil failed")

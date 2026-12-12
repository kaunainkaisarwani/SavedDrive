// Draws Resources/AppIcon.icns. Run: swift scripts/make-icon.swift  (needs a logged-in GUI session)
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS icon grid: 824/1024 body with a soft shadow.
    let inset = s * 0.098
    let body = NSRect(x: inset, y: inset * 1.15, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
    let shadow = NSShadow()
    shadow.shadowBlurRadius = s * 0.02
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.008)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.white.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    let gradient = NSGradient(colors: [NSColor(srgbRed: 0.10, green: 0.56, blue: 0.96, alpha: 1),
                                       NSColor(srgbRed: 0.02, green: 0.36, blue: 0.78, alpha: 1)])!
    gradient.draw(in: path, angle: -90)

    // Folder shape.
    let fw = body.width * 0.62, fh = body.height * 0.46
    let fx = body.midX - fw / 2, fy = body.minY + body.height * 0.22
    let tab = NSBezierPath(roundedRect: NSRect(x: fx, y: fy + fh - fh * 0.08, width: fw * 0.42, height: fh * 0.22),
                           xRadius: fh * 0.08, yRadius: fh * 0.08)
    NSColor.white.withAlphaComponent(0.75).setFill()
    tab.fill()
    let folder = NSBezierPath(roundedRect: NSRect(x: fx, y: fy, width: fw, height: fh), xRadius: fh * 0.1, yRadius: fh * 0.1)
    NSColor.white.setFill()
    folder.fill()

    // Cloud on the folder.
    let cfg = NSImage.SymbolConfiguration(pointSize: fh * 0.62, weight: .semibold)
    if let cloud = NSImage(systemSymbolName: "icloud.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: cloud.size, flipped: false) { r in
            cloud.draw(in: r)
            NSColor(srgbRed: 0.05, green: 0.45, blue: 0.88, alpha: 1).set()
            r.fill(using: .sourceAtop)
            return true
        }
        let cw = cloud.size.width, ch = cloud.size.height
        tinted.draw(in: NSRect(x: body.midX - cw / 2, y: fy + (fh - ch) / 2 - fh * 0.03, width: cw, height: ch))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}
try! draw(1024).write(to: root.appendingPathComponent("build/AppIcon-preview.png"))
print("iconset written")

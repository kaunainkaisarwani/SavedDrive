// Draws site/og.png (1200x630), the picture shown when the website link is shared.
// Run: swift scripts/make-og.swift  (from the repo root, after scripts/make-icon.swift)
import AppKit

let W = 1200, H = 630
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let all = NSRect(x: 0, y: 0, width: W, height: H)
NSGradient(colors: [NSColor(srgbRed: 0.04, green: 0.36, blue: 0.88, alpha: 1),
                    NSColor(srgbRed: 0.03, green: 0.27, blue: 0.71, alpha: 1)])!.draw(in: all, angle: -90)

let icon = NSImage(contentsOfFile: "site/icon.png")!
icon.draw(in: NSRect(x: 80, y: H - 80 - 96, width: 96, height: 96))
let name: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40, weight: .bold), .foregroundColor: NSColor.white]
"SavedDrive".draw(at: NSPoint(x: 196, y: H - 80 - 70), withAttributes: name)

let para = NSMutableParagraphStyle(); para.lineHeightMultiple = 0.95
let head: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 76, weight: .bold), .foregroundColor: NSColor.white,
                                           .paragraphStyle: para, .kern: -1.5]
"Unlimited cloud storage\nfor your Mac. Free.".draw(in: NSRect(x: 80, y: 150, width: 1060, height: 240), withAttributes: head)

let sub: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30, weight: .medium),
                                          .foregroundColor: NSColor(white: 1, alpha: 0.82)]
"Your Telegram Saved Messages as a Finder folder  ·  open source".draw(at: NSPoint(x: 80, y: 80), withAttributes: sub)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "site/og.png"))
print("og.png written")

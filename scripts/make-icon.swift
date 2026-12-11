// Renders UnZip's app icon (an original design: a stack of archive boxes with a zipper).
import AppKit
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(colors: [NSColor(calibratedRed: 0.20, green: 0.36, blue: 0.85, alpha: 1), NSColor(calibratedRed: 0.42, green: 0.20, blue: 0.70, alpha: 1)])!.draw(in: bg, angle: -90)
let colors: [NSColor] = [.systemRed, .systemGreen, .systemYellow]
for (i, c) in colors.enumerated() {
    let y = 250 + CGFloat(i) * 170
    let r = NSRect(x: 230 + CGFloat(i % 2) * 20, y: y, width: 540, height: 150)
    let p = NSBezierPath(roundedRect: r, xRadius: 28, yRadius: 28)
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSGradient(colors: [c.blended(withFraction: 0.25, of: .white)!, c.blended(withFraction: 0.15, of: .black)!])!.draw(in: p, angle: -90)
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    NSColor.white.withAlphaComponent(0.35).setStroke(); p.lineWidth = 6; p.stroke()
}
// Zipper running down the stack
let zx: CGFloat = 512
NSColor(white: 0.15, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: zx - 34, y: 230, width: 68, height: 540), xRadius: 14, yRadius: 14).fill()
NSColor(white: 0.85, alpha: 1).setFill()
var y: CGFloat = 250
while y < 750 {
    NSBezierPath(rect: NSRect(x: zx - 30, y: y, width: 28, height: 14)).fill()
    NSBezierPath(rect: NSRect(x: zx + 2, y: y + 14, width: 28, height: 14)).fill()
    y += 28
}
// Pull tab
let tab = NSBezierPath(roundedRect: NSRect(x: zx - 55, y: 740, width: 110, height: 150), xRadius: 30, yRadius: 30)
NSGradient(colors: [NSColor(white: 0.97, alpha: 1), NSColor(white: 0.7, alpha: 1)])!.draw(in: tab, angle: -90)
NSColor(white: 0.25, alpha: 1).setFill()
NSBezierPath(roundedRect: NSRect(x: zx - 22, y: 790, width: 44, height: 70), xRadius: 18, yRadius: 18).fill()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

import AppKit

// Draws the DragWatch app icon at 1024x1024.
// Usage: swift tools/make-icon.swift <output.png>
// The design: a window with two fading copies trailing behind it, as if being dragged.

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let size = 1024
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
  NSColor(deviceRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

// Icon body: the standard macOS rounded square with a soft drop shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = NSBezierPath(roundedRect: body, xRadius: 186, yRadius: 186)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.shadowBlurRadius = 24
shadow.set()
color(0x1c6fd6).setFill()
bodyPath.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(colors: [color(0x3fd0d4), color(0x2389e0), color(0x1b56c4)], atLocations: [0, 0.55, 1], colorSpace: .deviceRGB)?
  .draw(in: bodyPath, angle: -90)

// A gentle highlight along the top edge.
NSGraphicsContext.saveGraphicsState()
bodyPath.addClip()
NSGradient(colors: [NSColor.white.withAlphaComponent(0.22), NSColor.white.withAlphaComponent(0)])?
  .draw(in: NSRect(x: 100, y: 620, width: 824, height: 304), angle: -90)
NSGraphicsContext.restoreGraphicsState()

// Window and its trailing copies.
let main = NSRect(x: 396, y: 262, width: 452, height: 336)
let radius: CGFloat = 46
for (dx, dy, alpha) in [(-176.0, 156.0, 0.22), (-88.0, 78.0, 0.45)] {
  color(0xffffff, alpha).setFill()
  NSBezierPath(roundedRect: main.offsetBy(dx: dx, dy: dy), xRadius: radius, yRadius: radius).fill()
}

NSGraphicsContext.saveGraphicsState()
let windowShadow = NSShadow()
windowShadow.shadowColor = color(0x0b2f73, 0.35)
windowShadow.shadowOffset = NSSize(width: 0, height: -10)
windowShadow.shadowBlurRadius = 26
windowShadow.set()
NSColor.white.setFill()
let windowPath = NSBezierPath(roundedRect: main, xRadius: radius, yRadius: radius)
windowPath.fill()
NSGraphicsContext.restoreGraphicsState()

// Title bar: tinted strip with three dots.
NSGraphicsContext.saveGraphicsState()
windowPath.addClip()
color(0xdcebfb).setFill()
NSRect(x: main.minX, y: main.maxY - 78, width: main.width, height: 78).fill()
NSGraphicsContext.restoreGraphicsState()
for (i, hex) in [UInt32(0x2389e0), 0x3fb6d8, 0x8fd0ea].enumerated() {
  color(hex).setFill()
  NSBezierPath(ovalIn: NSRect(x: main.minX + 40 + CGFloat(i) * 46, y: main.maxY - 78 / 2 - 14, width: 28, height: 28)).fill()
}

NSGraphicsContext.current = nil
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")

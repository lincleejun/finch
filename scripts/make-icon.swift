// Draws the app icon: a wallpaper reduced to bold layers of scenery (sun, hills) on the macOS icon shape.
//   swift scripts/make-icon.swift <output.png> [pixelSize]     (bundle.sh runs this per size, then iconutil)
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 1024
precondition(size > 0)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
ctx.setAllowsAntialiasing(true)
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255)/255, green: CGFloat((hex >> 8) & 255)/255,
            blue: CGFloat(hex & 255)/255, alpha: alpha)
}
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}
func fill(_ p: NSBezierPath, _ hex: UInt32) { color(hex).setFill(); p.fill() }
func gradient(_ p: NSBezierPath, _ top: UInt32, _ bottom: UInt32) {
    NSGradient(starting: color(bottom), ending: color(top))!.draw(in: p, angle: 90)
}
func shadow(_ blur: CGFloat, _ y: CGFloat, _ alpha: CGFloat = 0.22, draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    // NSShadow uses device units, so scale it for the small exports too.
    let scale = CGFloat(size) / 1024
    let s = NSShadow(); s.shadowBlurRadius = blur * scale; s.shadowOffset = NSSize(width: 0, height: y * scale)
    s.shadowColor = NSColor.black.withAlphaComponent(alpha); s.set()
    ctx.beginTransparencyLayer(auxiliaryInfo: nil); draw(); ctx.endTransparencyLayer()
    NSGraphicsContext.restoreGraphicsState()
}
func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hex: UInt32) {
    fill(NSBezierPath(ovalIn: NSRect(x: x-r, y: y-r, width: r*2, height: r*2)), hex)
}
// Broad continuous corner transitions; the body is 824 × 824 on the 1024 canvas.
let body = NSBezierPath()
body.move(to: NSPoint(x: 340, y: 100)); body.line(to: NSPoint(x: 684, y: 100))
body.curve(to: NSPoint(x: 924, y: 340), controlPoint1: NSPoint(x: 874, y: 100), controlPoint2: NSPoint(x: 924, y: 150))
body.line(to: NSPoint(x: 924, y: 684))
body.curve(to: NSPoint(x: 684, y: 924), controlPoint1: NSPoint(x: 924, y: 874), controlPoint2: NSPoint(x: 874, y: 924))
body.line(to: NSPoint(x: 340, y: 924))
body.curve(to: NSPoint(x: 100, y: 684), controlPoint1: NSPoint(x: 150, y: 924), controlPoint2: NSPoint(x: 100, y: 874))
body.line(to: NSPoint(x: 100, y: 340))
body.curve(to: NSPoint(x: 340, y: 100), controlPoint1: NSPoint(x: 100, y: 150), controlPoint2: NSPoint(x: 150, y: 100)); body.close()
func beginBody(_ top: UInt32, _ bottom: UInt32) {
    shadow(22, -12, 0.23) { fill(body, bottom) }
    gradient(body, top, bottom)
}
func finish() throws {
    // A quiet top rim gives the silhouette an edge on light and dark backgrounds.
    NSGraphicsContext.saveGraphicsState(); body.addClip()
    let rim = NSAffineTransform(); rim.translateX(by: 0, yBy: -2)
    let inset = body.copy() as! NSBezierPath; inset.transform(using: rim as AffineTransform)
    color(0xFFFFFF, 0.23).setStroke(); inset.lineWidth = 2; inset.stroke()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.current?.flushGraphics()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
}

// A single edge-to-edge vista, reduced to bold scenery layers.
beginBody(0x343C78, 0x6D6B9F)
NSGraphicsContext.saveGraphicsState(); body.addClip()
// Warm disc anchors the composition without a literal photo-frame motif.
shadow(30, 0, 0.12) { disc(646, 665, 108, 0xFFC7A1) }
let distant = NSBezierPath(); distant.move(to: NSPoint(x: 70, y: 70)); distant.line(to: NSPoint(x: 70, y: 510))
distant.curve(to: NSPoint(x: 960, y: 583), controlPoint1: NSPoint(x: 335, y: 820), controlPoint2: NSPoint(x: 479, y: 344))
distant.line(to: NSPoint(x: 960, y: 70)); distant.close(); gradient(distant, 0xB4A8D6, 0x8179AE)
let middle = NSBezierPath(); middle.move(to: NSPoint(x: 70, y: 70)); middle.line(to: NSPoint(x: 70, y: 392))
middle.curve(to: NSPoint(x: 960, y: 429), controlPoint1: NSPoint(x: 411, y: 230), controlPoint2: NSPoint(x: 593, y: 741))
middle.line(to: NSPoint(x: 960, y: 70)); middle.close()
shadow(20, 12, 0.12) { gradient(middle, 0x85D2C0, 0x3F9E9F) }
let front = NSBezierPath(); front.move(to: NSPoint(x: 70, y: 70)); front.line(to: NSPoint(x: 70, y: 315))
front.curve(to: NSPoint(x: 960, y: 259), controlPoint1: NSPoint(x: 387, y: 488), controlPoint2: NSPoint(x: 638, y: 157))
front.line(to: NSPoint(x: 960, y: 70)); front.close()
shadow(16, 10, 0.1) { gradient(front, 0x246D80, 0x183E64) }
NSGraphicsContext.restoreGraphicsState()
try finish()

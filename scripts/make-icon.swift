// Draws the app icon, the SF Symbol "photo.on.rectangle.angled" on a rounded rectangle, into an
// .iconset folder. The menu bar uses the same symbol.
//   swift scripts/make-icon.swift <dir>/AppIcon.iconset     (bundle.sh runs this, then iconutil)
import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = points * scale, s = CGFloat(px)
    // An explicit bitmap: lockFocus would double the pixel size on a Retina display.
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let box = NSRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.1, dy: s * 0.1)
    NSGradient(starting: NSColor(red: 1.0, green: 0.72, blue: 0.25, alpha: 1), ending: NSColor(red: 0.93, green: 0.36, blue: 0.2, alpha: 1))!
        .draw(in: NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18), angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.4, weight: .regular).applying(.init(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        symbol.draw(in: NSRect(x: (s - symbol.size.width) / 2, y: (s - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height))
    }
    NSGraphicsContext.current?.flushGraphics()
    try rep.representation(using: .png, properties: [:])!
        .write(to: dir.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}

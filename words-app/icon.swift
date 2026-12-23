import AppKit
let out = CommandLine.arguments[1]
for (n, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let s = CGFloat(px), box = NSRect(x: s*0.1, y: s*0.1, width: s*0.8, height: s*0.8)
    NSColor(red: 0.06, green: 0.42, blue: 0.40, alpha: 1).setFill(); NSBezierPath(roundedRect: box, xRadius: s*0.18, yRadius: s*0.18).fill()
    let c = NSImage.SymbolConfiguration(pointSize: s*0.4, weight: .medium).applying(.init(paletteColors: [.white]))
    let i = NSImage(systemSymbolName: "character.book.closed.fill", accessibilityDescription: nil)!.withSymbolConfiguration(c)!
    i.draw(in: NSRect(x: (s-i.size.width)/2, y: (s-i.size.height)/2, width: i.size.width, height: i.size.height))
    NSGraphicsContext.restoreGraphicsState()
    try r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(n).png"))
}

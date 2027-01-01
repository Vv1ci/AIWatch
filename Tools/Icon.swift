import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let size = CGFloat(n * scale)
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: size / 1024)
    t.concat()
    let base = NSBezierPath(
      roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 211, yRadius: 211)
    NSGradient(
      starting: NSColor(red: 0.09, green: 0.22, blue: 0.28, alpha: 1),
      ending: NSColor(red: 0.02, green: 0.04, blue: 0.1, alpha: 1))!.draw(in: base, angle: -75)
    let ring = NSBezierPath()
    ring.appendArc(withCenter: NSPoint(x: 512, y: 512), radius: 287, startAngle: 78, endAngle: 372)
    ring.lineCapStyle = .round
    ring.lineWidth = 74
    NSColor(white: 0.96, alpha: 1).setStroke()
    ring.stroke()
    let mint = NSColor(red: 0.24, green: 0.95, blue: 0.73, alpha: 1)
    mint.setFill()
    NSBezierPath(ovalIn: NSRect(x: 639, y: 638, width: 151, height: 151)).fill()
    let pulse = NSBezierPath()
    pulse.move(to: NSPoint(x: 336, y: 494))
    for (x, y) in [(406, 494), (470, 620), (550, 400), (614, 511), (688, 511)] {
      pulse.line(to: NSPoint(x: x, y: y))
    }
    pulse.lineCapStyle = .round
    pulse.lineJoinStyle = .round
    pulse.lineWidth = 54
    mint.setStroke()
    pulse.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
    try rep.representation(using: .png, properties: [:])!.write(
      to: root.appendingPathComponent(name))
  }
}

// The picture behind the icons in the disk image: swift scripts/dmg-art.swift folder
import AppKit

let size = CGSize(width: 660, height: 420)
func rgb(_ v: Int, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a) }

for scale in [1, 2] {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let c = CGContext(data: nil, width: Int(size.width) * scale, height: Int(size.height) * scale, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(scale)
    // From the top, as Finder counts.
    c.translateBy(x: 0, y: size.height * k)
    c.scaleBy(x: k, y: -k)
    func gradient(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)! }
    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ v: Int, _ a: CGFloat) {
        c.drawRadialGradient(gradient([rgb(v, a), rgb(v, a * 0.35), rgb(v, 0)]), startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }
    c.drawLinearGradient(gradient([rgb(0x15112E), rgb(0x2A2266), rgb(0x1A1540)]), start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    glow(180, 235, 260, 0x6B5CFA, 0.75)
    glow(500, 250, 230, 0xF5A3C7, 0.30)
    glow(610, 20, 220, 0x6B5CFA, 0.45)

    func text(_ s: String, _ y: CGFloat, _ pt: CGFloat, _ w: NSFont.Weight, _ color: CGColor, kern: CGFloat = 0) {
        let f = NSFont.systemFont(ofSize: pt, weight: w), round = f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pt) } ?? f
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: round, .kern: kern, .foregroundColor: NSColor(cgColor: color)!]))
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: (size.width - CTLineGetTypographicBounds(l, nil, nil, nil) + kern) / 2, y: y)
        CTLineDraw(l, c)
    }
    text("gmux", 68, 38, .heavy, rgb(0xFFFFFF), kern: -0.5)
    text("Drag the mouse into Applications", 96, 14, .medium, rgb(0xFFFFFF, 0.66))

    for x in [180.0, 480.0] {
        let r = CGRect(x: x - 100, y: 132, width: 200, height: 218), p = CGPath(roundedRect: r, cornerWidth: 34, cornerHeight: 34, transform: nil)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -14 * k), blur: 34 * k, color: rgb(0x07051A, 0.55))
        c.addPath(p); c.setFillColor(rgb(0x3A3185)); c.fillPath()
        c.restoreGState()
        c.saveGState()
        c.addPath(p); c.clip()
        c.drawLinearGradient(gradient([rgb(0x8F83F5, 0.55), rgb(0x5A4EC0, 0.25), rgb(0x766BCB, 0.35)]), start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.maxX, y: r.maxY), options: [])
        c.restoreGState()
        c.saveGState()
        c.addPath(p); c.setLineWidth(1.2); c.replacePathWithStrokedPath(); c.clip()
        c.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.65), rgb(0xFFFFFF, 0.08), rgb(0xFFFFFF, 0.25)]), start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.maxX, y: r.maxY), options: [])
        c.restoreGState()
        // Finder writes names in black or in white; both can be read on this.
        c.addPath(CGPath(roundedRect: CGRect(x: x - 62, y: 303, width: 124, height: 28), cornerWidth: 14, cornerHeight: 14, transform: nil))
        c.setFillColor(rgb(0x766BCB)); c.fillPath()
    }
    // The prompt of the icon shows the way.
    c.setLineWidth(9); c.setLineCap(.round); c.setLineJoin(.round)
    for (i, a) in [0.3, 0.6, 1.0].enumerated() {
        let x = 305 + CGFloat(i) * 19
        c.addLines(between: [CGPoint(x: x, y: 221), CGPoint(x: x + 14, y: 235), CGPoint(x: x, y: 249)])
        c.setStrokeColor(rgb(0xF5A3C7, a)); c.strokePath()
    }
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    rep.size = size
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + (scale == 1 ? "/art.png" : "/art@2x.png")))
}

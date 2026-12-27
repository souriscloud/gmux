import AppKit

/// The mouse of the app icon (gmux.icon) in one colour, for the menu bar,
/// which tints it. Its face is a prompt, or how many wait.
enum Mark {
    static func image(waiting: Int = 0, height: CGFloat = 17) -> NSImage {
        // In the icon's own numbers, from its left ear to its chin.
        let k = height / 646, text = waiting > 99 ? "99" : String(waiting)
        let wider: CGFloat = waiting > 9 ? 130 : 0
        let i = NSImage(size: NSSize(width: ((792 + wider) * k).rounded(.up), height: height), flipped: true) { _ in
            let c = NSGraphicsContext.current!.cgContext
            c.scaleBy(x: k, y: k)
            c.translateBy(x: -116, y: -180)
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            c.setFillColor(.black)
            for x in [286, 738 + wider] { c.fillEllipse(in: CGRect(x: x - 170, y: 180, width: 340, height: 340)) }
            let head = CGRect(x: 222, y: 376, width: 580 + wider, height: 450)
            func fill(_ r: CGRect, _ radius: CGFloat) {
                c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
                c.fillPath()
            }
            // What is cut out shows the menu bar. The ears stand off a little.
            c.setBlendMode(.clear)
            fill(head.insetBy(dx: -34, dy: -34), 210)
            c.setBlendMode(.normal)
            fill(head, 176)
            c.setBlendMode(.clear)
            if waiting > 0 {
                let font = NSFont.systemFont(ofSize: 400, weight: .heavy), round = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 400) } ?? font
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: round, .kern: -14]))
                let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                c.textPosition = CGPoint(x: head.midX - b.midX, y: head.midY + b.midY)
                CTLineDraw(line, c)
            } else {
                c.setLineWidth(78)
                c.setLineCap(.round)
                c.setLineJoin(.round)
                c.addLines(between: [CGPoint(x: 372, y: 506), CGPoint(x: 478, y: 601), CGPoint(x: 372, y: 696)])
                c.strokePath()
                c.addLines(between: [CGPoint(x: 566, y: 696), CGPoint(x: 668, y: 696)])
                c.strokePath()
            }
            c.endTransparencyLayer()
            return true
        }
        i.isTemplate = true
        i.accessibilityDescription = waiting > 0 ? "gmux, \(waiting) waiting" : "gmux"
        return i
    }
}

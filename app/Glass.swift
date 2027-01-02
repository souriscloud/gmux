import AppKit

/// The look of everything that pops up: dark glass with soft light behind, in the
/// colour of the space in use.
enum Glass {
    static let soft = NSColor.white.withAlphaComponent(0.72), faint = NSColor.white.withAlphaComponent(0.5)

    /// `body` on glass. The light stands still: these come and go all day, and
    /// must cost nothing while they are there.
    static func view(_ body: NSView, _ size: NSSize, radius: CGFloat, light: About.Light) -> NSGlassEffectView {
        let g = NSGlassEffectView(frame: NSRect(origin: .zero, size: size))
        g.cornerRadius = radius
        g.tintColor = NSColor(srgbRed: 0.08, green: 0.06, blue: 0.18, alpha: 0.72)
        light.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(light, positioned: .below, relativeTo: nil)
        NSLayoutConstraint.activate([light.topAnchor.constraint(equalTo: body.topAnchor), light.bottomAnchor.constraint(equalTo: body.bottomAnchor), light.leadingAnchor.constraint(equalTo: body.leadingAnchor), light.trailingAnchor.constraint(equalTo: body.trailingAnchor)])
        g.contentView = body
        return g
    }

    /// Comes up a little towards the person. Keys count from the first moment.
    static func pop(_ v: NSView?) {
        guard StateView.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let v else { return }
        v.wantsLayer = true
        guard let l = v.layer else { return }
        // About its middle, wherever AppKit has put the anchor.
        let b = v.bounds, a = l.anchorPoint, k: CGFloat = 0.965
        let from = CATransform3DTranslate(CATransform3DMakeScale(k, k, 1), (0.5 - a.x) * b.width * (1 / k - 1), (0.5 - a.y) * b.height * (1 / k - 1), 0)
        let s = CASpringAnimation(keyPath: "transform"), f = CABasicAnimation(keyPath: "opacity")
        (s.fromValue, s.toValue, s.mass, s.stiffness, s.damping) = (from, CATransform3DIdentity, 1, 620, 38)
        s.duration = s.settlingDuration
        (f.fromValue, f.toValue, f.duration) = (0.2, 1, 0.11)
        l.add(s, forKey: "pop")
        l.add(f, forKey: "in")
    }

    /// A small button that is one of several.
    static func chip(_ b: NSButton, on: Bool, _ color: NSColor) {
        b.layer?.cornerRadius = 12
        b.layer?.borderWidth = 1
        b.layer?.backgroundColor = (on ? color.withAlphaComponent(0.42) : NSColor.white.withAlphaComponent(0.06)).cgColor
        b.layer?.borderColor = (on ? color.withAlphaComponent(0.8) : NSColor.white.withAlphaComponent(0.10)).cgColor
        b.contentTintColor = on ? .white : soft
        b.setAccessibilityValue(on ? "selected" : "")
    }
}

/// Keys as small caps, drawn in one go; `⇧⌘D`, or words between: `⏎ choose`.
final class KeyCaps: NSView {
    private var parts: [(String, Bool)] = [], shown = ""
    private static let signs = Set("⌘⇧⌥⌃⏎⇥←→↑↓"), font = Help.rounded(11, .semibold), plain = NSFont.systemFont(ofSize: 11)

    /// All of it keys, but for `words`, where only signs and `esc` or `?` are.
    func set(_ t: String, words: Bool = false) {
        guard t != shown else { return }
        shown = t
        parts = words ? t.split(separator: " ").flatMap { w -> [(String, Bool)] in
            if w == "·" { return [("  ·  ", false)] }
            if w == "␣" { return [("Space", true)] }
            if ["esc", "?", "T", "N"].contains(w) { return [(String(w), true)] }
            if w.hasSuffix("Space"), w.count > 5 { return w.dropLast(5).map { (String($0), true) } + [("Space", true)] }
            return w.contains(where: KeyCaps.signs.contains) ? w.map { (String($0), true) } : [(String(w), false)]
        } : t.map { (String($0), true) }
        setAccessibilityLabel(t)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private func width(_ i: Int) -> CGFloat {
        let (t, key) = parts[i], w = (t as NSString).size(withAttributes: [.font: key ? KeyCaps.font : KeyCaps.plain]).width.rounded(.up)
        return key ? max(18, w + 8) : w
    }
    /// Words belong to the key before them, and the next key begins something new.
    private func gap(_ i: Int) -> CGFloat { i == 0 ? 0 : parts[i].1 && parts[i - 1].1 ? 2 : parts[i].1 ? 12 : 4 }

    override var intrinsicContentSize: NSSize { NSSize(width: parts.indices.reduce(0) { $0 + gap($1) + width($1) }, height: 18) }
    override func isAccessibilityElement() -> Bool { !parts.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func draw(_: NSRect) {
        var x: CGFloat = 0
        for i in parts.indices {
            let (t, key) = parts[i], w = width(i), a: [NSAttributedString.Key: Any] = [.font: key ? KeyCaps.font : KeyCaps.plain, .foregroundColor: key ? NSColor.white.withAlphaComponent(0.88) : Glass.soft]
            x += gap(i)
            if key {
                let r = NSBezierPath(roundedRect: NSRect(x: x + 0.5, y: 0.5, width: w - 1, height: 17), xRadius: 5, yRadius: 5)
                NSColor.white.withAlphaComponent(0.12).setFill()
                r.fill()
                NSColor.white.withAlphaComponent(0.17).setStroke()
                r.stroke()
            }
            let s = (t as NSString).size(withAttributes: a)
            (t as NSString).draw(at: NSPoint(x: x + (w - s.width) / 2, y: (18 - s.height) / 2), withAttributes: a)
            x += w
        }
    }
}

/// The chosen line of a list.
final class GlassRow: NSTableRowView {
    var tint = Help.lilac
    override var isEmphasized: Bool { get { true } set {} }
    override func drawSelection(in _: NSRect) {
        let r = NSBezierPath(roundedRect: bounds.insetBy(dx: 8.5, dy: 1.5), xRadius: 11, yRadius: 11)
        NSGradient(starting: tint.withAlphaComponent(0.46), ending: tint.withAlphaComponent(0.26))?.draw(in: r, angle: 0)
        tint.withAlphaComponent(0.6).setStroke()
        r.stroke()
    }
}

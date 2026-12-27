import AppKit

enum Doing: String {
    case idle, working, done, error, auth, question, approval

    var words: String {
        switch self {
        case .idle: "idle"
        case .working: "working"
        case .done: "finished"
        case .error: "failed"
        case .auth: "needs you to sign in"
        case .question: "has a question"
        case .approval: "needs approval"
        }
    }
    var blocked: Bool { [.auth, .question, .approval].contains(self) }
    var needs: Bool { blocked || self == .done || self == .error }
    /// Most urgent last.
    var rank: Int { [.idle, .working, .done, .error, .auth, .question, .approval].firstIndex(of: self)! }

    var color: NSColor {
        switch self {
        case .idle: .tertiaryLabelColor
        case .working: .white
        case .done: .systemGreen
        case .error: .systemRed
        case .auth, .approval: .systemOrange
        case .question: .systemYellow
        }
    }
    fileprivate var symbol: String? {
        switch self {
        case .idle, .working: nil
        case .done: "checkmark"
        case .error: "exclamationmark"
        case .auth: "key.fill"
        case .question: "questionmark"
        case .approval: "hand.raised.fill"
        }
    }
}

/// The state of a session as a small icon that turns, pulses and changes
/// smoothly. Core Animation runs it, so the app itself does nothing.
final class StateView: NSView {
    struct Look: Equatable {
        var doing = Doing.idle
        var muted = false
        var progress: Int?
        /// A plain command runs, of which no more is known.
        var busy = false
    }

    static var animates = true
    private(set) var look = Look()
    private let small: Bool
    private let halo = CALayer(), disc = CALayer(), ring = CAShapeLayer(), track = CAShapeLayer()

    init(small: Bool = false) {
        self.small = small
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for l in [halo, track, ring, disc] {
            l.opacity = 0
            layer?.addSublayer(l)
        }
        for r in [track, ring] {
            r.fillColor = nil
            r.lineWidth = small ? 1.5 : 2
            r.lineCap = .round
        }
        disc.contentsGravity = .center
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [halo, disc, ring, track] { l.frame = bounds }
        for l in [halo, disc] { l.cornerRadius = bounds.height / 2 }
        let p = CGPath(ellipseIn: bounds.insetBy(dx: small ? 1 : 2, dy: small ? 1 : 2), transform: nil)
        // From the top, clockwise.
        for r in [ring, track] { r.path = p; r.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2).scaledBy(x: 1, y: -1)) }
        CATransaction.commit()
    }

    private static var glyphs: [String: CGImage] = [:]
    private func glyph(_ s: String, _ color: NSColor) -> CGImage? {
        let scale = window?.backingScaleFactor ?? 2, key = "\(s)\(scale)\(color)"
        disc.contentsScale = scale
        if let g = StateView.glyphs[key] { return g }
        guard let i = NSImage(systemSymbolName: s, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 8.5, weight: .heavy).applying(.init(paletteColors: [color]))) else { return nil }
        var r = NSRect(origin: .zero, size: i.size)
        let g = i.cgImage(forProposedRect: &r, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        StateView.glyphs[key] = g
        return g
    }

    func set(_ new: Look) {
        guard new != look else { return }
        let was = look
        look = new
        setAccessibilityLabel(new.doing == .idle ? (new.muted ? "muted" : new.busy ? "running" : "") : new.doing.words + (new.muted ? ", muted" : ""))
        layoutSubtreeIfNeeded()
        let d = new.doing, moves = StateView.animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setAnimationDuration(moves ? 0.25 : 0)
        let turning = d == .working || (d == .idle && new.busy)
        ring.opacity = turning ? (new.busy && d == .idle ? 0.35 : 1) : 0
        ring.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        ring.strokeEnd = d == .working ? new.progress.map { max(CGFloat($0) / 100, 0.03) } ?? 0.28 : 1
        track.opacity = d == .working ? 1 : 0
        track.strokeColor = NSColor.white.withAlphaComponent(0.2).cgColor
        let quiet = d == .idle && new.muted && !new.busy && !small
        disc.opacity = d.needs ? (new.muted ? 0.4 : 1) : quiet ? 0.5 : 0
        if d.needs || quiet {
            disc.backgroundColor = quiet ? NSColor.clear.cgColor : d.color.cgColor
            disc.contents = small ? nil : quiet ? glyph("bell.slash.fill", .secondaryLabelColor) : d.symbol.flatMap { glyph($0, d == .question ? .black : .white) }
        }
        halo.backgroundColor = d.color.cgColor
        CATransaction.commit()

        ring.removeAnimation(forKey: "turn")
        halo.removeAnimation(forKey: "pulse")
        guard moves else { return }
        if d == .working, new.progress == nil {
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.byValue = -2 * Double.pi
            a.duration = 1
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            ring.add(a, forKey: "turn")
        }
        if d.blocked, !new.muted {
            let s = CABasicAnimation(keyPath: "transform.scale"), o = CABasicAnimation(keyPath: "opacity"), g = CAAnimationGroup()
            (s.fromValue, s.toValue, o.fromValue, o.toValue) = (1, small ? 2.2 : 1.8, 0.55, 0)
            g.animations = [s, o]
            g.duration = 1.6
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            g.repeatCount = .infinity
            g.isRemovedOnCompletion = false
            halo.add(g, forKey: "pulse")
        }
        if d.needs, was.doing != d {
            let pop = CASpringAnimation(keyPath: "transform.scale")
            (pop.fromValue, pop.toValue, pop.damping, pop.stiffness, pop.mass) = (0.3, 1, 11, 260, 0.8)
            pop.duration = pop.settlingDuration
            disc.add(pop, forKey: "pop")
        }
    }
}

/// A label with a thin bar: context, or a part of the plan.
final class Gauge: NSView {
    private let text = NSTextField(labelWithString: ""), bar = CALayer(), track = CALayer()
    private var value = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        text.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        text.textColor = .secondaryLabelColor
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        for l in [track, bar] {
            l.cornerRadius = 1.5
            layer?.addSublayer(l)
        }
        track.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leadingAnchor), text.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.topAnchor.constraint(equalTo: topAnchor), heightAnchor.constraint(equalToConstant: 20), widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    static func color(_ percent: Int) -> NSColor { percent >= 90 ? .systemRed : percent >= 70 ? .systemOrange : .white.withAlphaComponent(0.75) }

    func set(_ label: String, _ percent: Int, _ tip: String) {
        let t = "\(label) \(percent)%"
        if text.stringValue != t { text.stringValue = t }
        toolTip = tip
        setAccessibilityLabel(tip)
        value = percent
        bar.backgroundColor = Gauge.color(percent).cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        track.frame = NSRect(x: 1, y: 1, width: bounds.width - 2, height: 3)
        CATransaction.begin()
        CATransaction.setAnimationDuration(StateView.animates ? 0.4 : 0)
        bar.frame = NSRect(x: 1, y: 1, width: max((bounds.width - 2) * CGFloat(value) / 100, 3), height: 3)
        CATransaction.commit()
    }
}

/// Right in the title bar: the session in use, in its agent's own numbers.
final class Header: NSTitlebarAccessoryViewController {
    private let row = NSStackView()
    private var gauges: [Gauge] = []

    init() {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .right
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 14)
        row.frame = NSRect(x: 0, y: 0, width: 10, height: 36)
        view = row
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ s: Session?, _ l: Layout) {
        var all: [(String, Int, String)] = []
        if let s, s.kind != .shell {
            let who = s.kind.title + ((s.model ?? "").isEmpty ? "" : " · " + s.model!)
            if l.on("context"), let c = s.context { all.append(("Context", c, "\(who): \(c)% of the context is used")) }
            let now = Date().timeIntervalSince1970
            if l.on("limits") {
                // A window that has started over since is not worth showing.
                for x in s.limits ?? [] where x.resets == 0 || Double(x.resets) > now {
                    let when = x.resets == 0 ? "" : ", starts over " + RelativeDateTimeFormatter().localizedString(for: Date(timeIntervalSince1970: Double(x.resets)), relativeTo: Date())
                    all.append((x.label, x.used, "\(s.kind.title): \(x.used)% of the \(x.label) limit is used\(when)"))
                }
            }
        }
        while gauges.count > all.count { gauges.removeLast().removeFromSuperview() }
        while gauges.count < all.count {
            gauges.append(Gauge())
            row.addArrangedSubview(gauges.last!)
        }
        for (g, a) in zip(gauges, all) { g.set(a.0, a.1, a.2) }
        let w = max(row.fittingSize.width, 1)
        if row.frame.width != w { row.setFrameSize(NSSize(width: w, height: 36)) }
    }
}

/// Over the spaces: someone waits in another one.
final class Elsewhere: NSView {
    private let icon = StateView(), text = NSTextField(labelWithString: ""), keys = NSTextField(labelWithString: "⌥⌘U")
    private var tall: NSLayoutConstraint!
    var onPress: () -> Void = {}

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = false
        alphaValue = 0
        text.font = .systemFont(ofSize: 11, weight: .semibold)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        keys.font = .systemFont(ofSize: 10)
        keys.textColor = .secondaryLabelColor
        for v in [icon, text, keys] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        tall = heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            tall, icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8), text.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -6),
            keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ waiting: [(Session, Space)]) {
        if let first = waiting.first {
            let d = first.0.doing
            icon.set(.init(doing: d))
            layer?.backgroundColor = d.color.withAlphaComponent(0.22).cgColor
            let names = NSOrderedSet(array: waiting.map(\.1.name)).array.map { $0 as! String }.joined(separator: ", ")
            text.stringValue = waiting.count == 1 ? "\(first.0.name) · \(names)" : "\(waiting.count) in \(names)"
            toolTip = waiting.map { "\($0.0.name) \($0.0.doing.words) (\($0.1.name))" }.joined(separator: "\n")
            setAccessibilityLabel(text.stringValue)
        }
        let h: CGFloat = waiting.isEmpty ? 0 : 32
        guard tall.constant != h else { return }
        NSAnimationContext.runAnimationGroup { c in
            c.duration = StateView.animates ? 0.25 : 0
            c.allowsImplicitAnimation = true
            tall.animator().constant = h
            animator().alphaValue = h == 0 ? 0 : 1
            superview?.layoutSubtreeIfNeeded()
        }
    }

    override func mouseDown(with _: NSEvent) { onPress() }
    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}

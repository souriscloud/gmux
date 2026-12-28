import AppKit

/// What gmux is, which version, and everything about updates in one window.
final class About: NSObject, NSWindowDelegate {
    private final class Panel: NSWindow {
        override func cancelOperation(_: Any?) { performClose(nil) }
    }

    private unowned let c: Controller
    private let window = Panel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 668), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
    private let light = Light(), icon = Tilt(), sign = NSImageView(), title = NSTextField(labelWithString: ""), sub = NSTextField(wrappingLabelWithString: "")
    private let button = Press(), bar = Bar(), head = NSTextField(labelWithString: ""), notes = NSTextField(wrappingLabelWithString: "")
    private let scroll = Fade(), auto = NSSwitch(), service = NSTextField(labelWithString: "")
    // The system's own greys are lost on the colours behind.
    private static let soft = NSColor.white.withAlphaComponent(0.7), lilac = NSColor(srgbRed: 0.76, green: 0.71, blue: 1, alpha: 1)
    private var symbol = "", clock: Timer?
    var isVisible: Bool { window.isVisible }
    var number: Int { window.windowNumber }
    var words: String { title.stringValue }

    init(_ c: Controller) {
        self.c = c
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "About gmux"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        for b in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(b)?.isHidden = true }

        func rounded(_ pt: CGFloat, _ w: NSFont.Weight) -> NSFont {
            let f = NSFont.systemFont(ofSize: pt, weight: w)
            return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pt) } ?? f
        }
        let name = NSTextField(labelWithString: "gmux")
        name.font = rounded(38, .heavy)
        let version = Pill("Version \(Updater.version)")
        let line = NSTextField(labelWithString: "A home for long-running coding agents")
        line.font = .systemFont(ofSize: 13)
        line.textColor = About.soft

        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 20
        card.layer?.cornerCurve = .continuous
        card.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.07).cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        sign.symbolConfiguration = .init(pointSize: 22, weight: .semibold)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        sub.font = .systemFont(ofSize: 11.5)
        sub.textColor = About.soft
        sub.maximumNumberOfLines = 3
        for t in [title, sub] { t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        button.target = self
        let rule = NSView()
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
        head.font = rounded(12, .bold)
        head.textColor = About.lilac
        notes.isSelectable = false
        let page = Page()
        page.translatesAutoresizingMaskIntoConstraints = false
        notes.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(notes)
        scroll.documentView = page
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        let by = NSTextField(labelWithString: "Update by itself")
        by.font = .systemFont(ofSize: 12)
        auto.controlSize = .small
        auto.target = self
        auto.action = #selector(automatic)
        auto.setAccessibilityLabel("Update by itself")
        for v in [sign, title, sub, button, bar, rule, head, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }

        service.font = .systemFont(ofSize: 11)
        service.textColor = About.soft
        let links = NSStackView(views: [link("GitHub", #selector(home)), link("Terminal by Ghostty", #selector(ghostty)), link("Licences", #selector(licences))])
        links.spacing = 14
        let body = NSView()
        light.frame = window.contentLayoutRect
        for v in [light, icon, name, version, line, card, by, auto, service, links] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            light.topAnchor.constraint(equalTo: body.topAnchor), light.bottomAnchor.constraint(equalTo: body.bottomAnchor), light.leadingAnchor.constraint(equalTo: body.leadingAnchor), light.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            icon.topAnchor.constraint(equalTo: body.topAnchor, constant: 34), icon.centerXAnchor.constraint(equalTo: body.centerXAnchor), icon.widthAnchor.constraint(equalToConstant: 132), icon.heightAnchor.constraint(equalToConstant: 132),
            name.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 2), name.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            line.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 0), line.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            version.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 10), version.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            card.topAnchor.constraint(equalTo: version.bottomAnchor, constant: 20), card.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 22), card.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -22),
            sign.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16), sign.centerYAnchor.constraint(equalTo: card.topAnchor, constant: 37), sign.widthAnchor.constraint(equalToConstant: 30), sign.heightAnchor.constraint(equalToConstant: 30),
            title.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 12), title.topAnchor.constraint(equalTo: card.topAnchor, constant: 18), title.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -10),
            sub.leadingAnchor.constraint(equalTo: title.leadingAnchor), sub.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3), sub.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -10),
            button.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14), button.centerYAnchor.constraint(equalTo: sign.centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16), bar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16), bar.topAnchor.constraint(equalTo: card.topAnchor, constant: 86), bar.heightAnchor.constraint(equalToConstant: 5),
            rule.leadingAnchor.constraint(equalTo: bar.leadingAnchor), rule.trailingAnchor.constraint(equalTo: bar.trailingAnchor), rule.centerYAnchor.constraint(equalTo: bar.centerYAnchor), rule.heightAnchor.constraint(equalToConstant: 1),
            head.leadingAnchor.constraint(equalTo: bar.leadingAnchor), head.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 13),
            scroll.leadingAnchor.constraint(equalTo: bar.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: bar.trailingAnchor), scroll.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 7), scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            notes.topAnchor.constraint(equalTo: page.topAnchor), notes.leadingAnchor.constraint(equalTo: page.leadingAnchor), notes.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -6), notes.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -14),
            by.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 15), by.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16), auto.centerYAnchor.constraint(equalTo: by.centerYAnchor), auto.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            service.topAnchor.constraint(equalTo: by.bottomAnchor, constant: 18), service.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            links.topAnchor.constraint(equalTo: service.bottomAnchor, constant: 7), links.centerXAnchor.constraint(equalTo: body.centerXAnchor), links.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -20),
        ])
        let glass = NSGlassEffectView(frame: window.contentLayoutRect)
        glass.cornerRadius = 26
        glass.tintColor = NSColor(srgbRed: 0.09, green: 0.07, blue: 0.2, alpha: 0.7)
        glass.contentView = body
        window.contentView = glass
        window.setContentSize(NSSize(width: 420, height: 668))
    }

    private func link(_ t: String, _ a: Selector) -> NSButton {
        let b = NSButton(title: t, target: self, action: a)
        b.isBordered = false
        b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: About.lilac])
        return b
    }

    @objc private func home() { c.openHome() }
    @objc private func licences() { if let f = Bundle.main.url(forResource: "Licences", withExtension: "txt") { NSWorkspace.shared.open(f) } }
    @objc private func ghostty() { NSWorkspace.shared.open(URL(string: "https://ghostty.org")!) }
    @objc private func automatic() { Service.edit("option", ["key": "update", "on": auto.state == .on]) }
    @objc private func check() { c.updater.look() }
    @objc private func restart() { c.updateNow() }

    func open() {
        renew()
        if !window.isVisible {
            let area = c.window.isVisible ? c.window.frame : NSScreen.main?.visibleFrame ?? .zero
            window.setFrameOrigin(NSPoint(x: (area.midX - window.frame.width / 2).rounded(), y: (area.midY - window.frame.height / 2).rounded()))
            if let s = NSScreen.main { window.setFrame(window.constrainFrameRect(window.frame, to: s), display: false) }
        }
        if Controller.test == nil {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else { window.orderBack(nil) }
        light.moves = StateView.animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // "a minute ago" goes on; only while somebody can see it.
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.renew() }
        clock?.tolerance = 5
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let s = Service.status()
            let t = s.map { $0.hung ?? false ? "The background service is not answering" : "\($0.sessions == 0 ? "No" : String($0.sessions)) session\($0.sessions == 1 ? "" : "s") in the background  ·  \(ByteCountFormatter.string(fromByteCount: $0.bytes, countStyle: .memory))" + ($0.current ? "" : "  ·  service \($0.version)") } ?? "The background service is stopped"
            DispatchQueue.main.async { self?.service.stringValue = t }
        }
    }

    func close() { window.close() }
    func windowWillClose(_: Notification) {
        light.moves = false
        clock?.invalidate()
        clock = nil
        if !symbol.isEmpty { sign.removeAllSymbolEffects() }
        symbol = ""
        // With it gone nobody watches, and an update may go in by itself.
        DispatchQueue.main.async { [c] in c.updateReady() }
    }

    /// Everything that can change, as it is now.
    func renew() {
        let u = c.updater, p = u.phase
        auto.state = c.world.layout.on("update") ? .on : .off
        var (s, color, t, d) = ("", NSColor.white, "", ""), (act, name, chief): (Selector?, String, Bool) = (nil, "", false), progress: Double?
        let when = u.checked.map { d in -d.timeIntervalSinceNow < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: d, relativeTo: Date()) }
        switch p {
        case .idle: (s, color, t, d) = ("arrow.trianglehead.2.clockwise", .systemIndigo, "Updates", when.map { "Checked \($0)" } ?? "Not checked yet"); (act, name) = (#selector(check), "Check Now")
        case .checking: (s, color, t, d) = ("arrow.trianglehead.2.clockwise", .systemIndigo, "Looking for a newer gmux…", "Asking GitHub"); progress = -1
        case let .loading(v, done, all):
            func mb(_ n: Int64) -> String { String(format: "%.1f", Double(n) / 1_000_000) }
            (s, color, t, d) = ("arrow.down.circle.fill", .systemIndigo, "Downloading gmux \(v)", all > 0 ? "\(mb(done)) of \(mb(all)) MB" : "\(mb(done)) MB"); progress = all > 0 ? Double(done) / Double(all) : -1
        case let .verifying(v): (s, color, t, d) = ("checkmark.shield.fill", .systemIndigo, "Verifying gmux \(v)", "It has to be signed by the maker of gmux"); progress = 1
        case let .ready(v): (s, color, t, d) = ("sparkles", .systemPink, "gmux \(v) is ready", "Your sessions keep running"); (act, name, chief) = (#selector(restart), "Restart", true)
        case .current: (s, color, t, d) = ("checkmark.circle.fill", .systemGreen, "gmux is up to date", when.map { "Checked \($0)" } ?? ""); (act, name) = (#selector(check), "Check Again")
        case let .failed(why): (s, color, t, d) = ("exclamationmark.triangle.fill", .systemOrange, "Could not check for updates", why); (act, name) = (#selector(check), "Try Again")
        }
        if title.stringValue != t { title.stringValue = t }
        if sub.stringValue != d { sub.stringValue = d }
        sub.toolTip = d
        button.isHidden = act == nil
        button.action = act
        button.keyEquivalent = chief ? "\r" : ""
        button.say(name, chief: chief)
        bar.set(progress)
        let key = s + (p == .checking ? "*" : "")
        if key != symbol {
            let first = symbol.isEmpty
            symbol = key
            sign.removeAllSymbolEffects(animated: false)
            sign.contentTintColor = color
            let i = NSImage(systemSymbolName: s, accessibilityDescription: nil) ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)!
            let moves = StateView.animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if first || !moves { sign.image = i } else { sign.setSymbolImage(i, contentTransition: .replace.downUp) }
            if moves, p == .checking { sign.addSymbolEffect(.rotate, options: .repeat(.continuous)) }
            if moves, chief || p == .current, !first { sign.addSymbolEffect(.bounce, options: .nonRepeating) }
            if !first { NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [.announcement: t, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        let (v, text) = u.news
        let h = "What's new in \(v)"
        if head.stringValue != h || notes.stringValue.isEmpty {
            head.stringValue = h
            notes.attributedStringValue = About.styled(text)
            window.contentView?.layoutSubtreeIfNeeded()
            scroll.documentView?.scroll(.zero)
        }
    }

    /// The lines of one section of CHANGELOG.md. Only bold means something in
    /// there; whatever else arrives stays plain text and cannot be clicked.
    static func styled(_ text: String) -> NSAttributedString {
        let out = NSMutableAttributedString(), p = NSMutableParagraphStyle()
        p.paragraphSpacing = 9
        p.lineSpacing = 1.5
        for l in text.split(separator: "\n") where l.hasPrefix("- ") {
            for (i, part) in String(l.dropFirst(2)).components(separatedBy: "**").enumerated() where !part.isEmpty {
                // The bold start of a line stands by itself.
                let bold = i % 2 == 1, t = bold && i == 1 ? part.trimmingCharacters(in: CharacterSet(charactersIn: ".")) + "\u{2028}" : i == 2 ? part.trimmingCharacters(in: .whitespaces) : part
                out.append(NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: bold ? .semibold : .regular), .foregroundColor: bold ? NSColor.white : soft, .paragraphStyle: p]))
            }
            out.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p]))
        }
        if out.length == 0 { return NSAttributedString(string: "No notes for this one.", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor]) }
        out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        return out
    }

    private final class Page: NSView { override var isFlipped: Bool { true } }

    /// Text goes out softly at the lower edge, so that it is seen to go on.
    private final class Fade: NSScrollView {
        private let shade = CAGradientLayer()
        override func layout() {
            super.layout()
            wantsLayer = true
            if layer?.mask == nil {
                shade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor]
                shade.locations = [0, 1]
                layer?.mask = shade
            }
            let up = layer?.contentsAreFlipped() ?? false
            (shade.startPoint, shade.endPoint) = (CGPoint(x: 0.5, y: up ? 1 : 0), CGPoint(x: 0.5, y: up ? 1 - 26 / max(26, bounds.height) : 26 / max(26, bounds.height)))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shade.frame = bounds
            CATransaction.commit()
        }
    }

    private final class Press: NSButton {
        private let fill = CAGradientLayer()
        private var chief = false, inside = false
        init() {
            super.init(frame: .zero)
            isBordered = false
            wantsLayer = true
            layer?.cornerRadius = 15
            layer?.borderWidth = 1
            (fill.startPoint, fill.endPoint) = (CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1))
            fill.cornerRadius = 15
            layer?.insertSublayer(fill, at: 0)
            layer?.shadowColor = NSColor(srgbRed: 0.55, green: 0.4, blue: 1, alpha: 1).cgColor
            layer?.shadowRadius = 12
            layer?.shadowOffset = .zero
            layer?.masksToBounds = false
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: attributedTitle.size().width.rounded(.up) + 30, height: 30) }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fill.frame = bounds
            CATransaction.commit()
        }
        func say(_ t: String, chief on: Bool) {
            guard t != title || on != chief else { return }
            chief = on
            attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: NSColor.white])
            invalidateIntrinsicContentSize()
            paint()
        }
        private func paint() {
            let k: CGFloat = isHighlighted ? 0.75 : inside ? 1 : 0.88
            fill.colors = chief ? [NSColor(srgbRed: 0.47 * k, green: 0.38 * k, blue: k, alpha: 1).cgColor, NSColor(srgbRed: 0.88 * k, green: 0.42 * k, blue: 0.78 * k, alpha: 1).cgColor]
                : [NSColor.white.withAlphaComponent(0.16 * k).cgColor, NSColor.white.withAlphaComponent(0.10 * k).cgColor]
            layer?.borderColor = NSColor.white.withAlphaComponent(chief ? 0.35 : 0.18).cgColor
            layer?.shadowOpacity = chief ? 0.7 : 0
        }
        override var isHighlighted: Bool { didSet { paint() } }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
        }
        override func mouseEntered(with _: NSEvent) { inside = true; paint() }
        override func mouseExited(with _: NSEvent) { inside = false; paint() }
    }

    private final class Pill: NSView {
        init(_ t: String) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 11
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
            let l = NSTextField(labelWithString: t)
            l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
            NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 22), l.centerYAnchor.constraint(equalTo: centerYAnchor), l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11), l.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11)])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    /// How far it is; below zero: nobody knows.
    private final class Bar: NSView {
        private let fill = CAGradientLayer()
        private var now: Double?
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 2.5
            layer?.masksToBounds = true
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
            fill.colors = [NSColor(srgbRed: 0.42, green: 0.36, blue: 0.98, alpha: 1).cgColor, NSColor(srgbRed: 0.96, green: 0.64, blue: 0.78, alpha: 1).cgColor]
            (fill.startPoint, fill.endPoint, fill.cornerRadius) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5), 2.5)
            layer?.addSublayer(fill)
            isHidden = true
        }
        required init?(coder: NSCoder) { fatalError() }

        func set(_ p: Double?) {
            guard p != now else { return }
            now = p
            isHidden = p == nil
            place()
        }
        override func layout() { super.layout(); place() }
        private func place() {
            guard let p = now, bounds.width > 0 else { return fill.removeAllAnimations() }
            if p < 0 {
                fill.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.35, height: bounds.height)
                guard fill.animation(forKey: "to and fro") == nil else { return }
                let a = CABasicAnimation(keyPath: "position.x")
                (a.fromValue, a.toValue, a.duration, a.repeatCount) = (-bounds.width * 0.2, bounds.width * 1.2, 1.1, .infinity)
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                fill.add(a, forKey: "to and fro")
            } else {
                fill.removeAnimation(forKey: "to and fro")
                fill.frame = CGRect(x: 0, y: 0, width: max(5, bounds.width * min(1, p)), height: bounds.height)
            }
        }
    }

    /// The colours of the icon, drifting slowly behind the glass's content.
    final class Light: NSView {
        private var spots: [CAGradientLayer] = []
        private let all: [(NSColor, CGPoint, CGFloat)] = [
            (NSColor(srgbRed: 0.42, green: 0.36, blue: 0.98, alpha: 0.75), CGPoint(x: 0.5, y: 0.84), 1.25),
            (NSColor(srgbRed: 0.96, green: 0.50, blue: 0.74, alpha: 0.38), CGPoint(x: 0.95, y: 0.62), 1.0),
            (NSColor(srgbRed: 0.20, green: 0.50, blue: 0.98, alpha: 0.35), CGPoint(x: 0.02, y: 0.25), 1.1),
        ]
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor(srgbRed: 0.10, green: 0.07, blue: 0.27, alpha: 0.5).cgColor
            for (c, _, _) in all {
                let g = CAGradientLayer()
                g.type = .radial
                (g.startPoint, g.endPoint) = (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 1, y: 1))
                g.colors = [c.cgColor, c.withAlphaComponent(c.alphaComponent * 0.35).cgColor, c.withAlphaComponent(0).cgColor]
                g.locations = [0, 0.45, 1]
                layer?.addSublayer(g)
                spots.append(g)
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func hitTest(_: NSPoint) -> NSView? { nil }
        /// In the colour of the space in use.
        func tone(_ c: NSColor) {
            for (g, a) in [(spots[0], 0.55), (spots[1], 0.26)] { g.colors = [a, a * 0.35, 0].map { c.withAlphaComponent($0).cgColor } }
        }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (g, (_, at, size)) in zip(spots, all) {
                let d = bounds.width * size
                g.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                g.position = CGPoint(x: bounds.width * at.x, y: bounds.height * at.y)
            }
            CATransaction.commit()
        }
        var moves = false {
            didSet {
                spots.forEach { $0.removeAllAnimations() }
                guard moves else { return }
                for (i, g) in spots.enumerated() {
                    for (k, path) in ["transform.translation.x", "transform.translation.y"].enumerated() {
                        let a = CABasicAnimation(keyPath: path)
                        (a.fromValue, a.toValue) = (i % 2 == k ? -42 : 46, i % 2 == k ? 46 : -42)
                        (a.duration, a.autoreverses, a.repeatCount) = (7 + Double(i) * 2 + Double(k) * 3, true, .infinity)
                        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        // It is slow; nobody sees more pictures than these.
                        a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
                        g.add(a, forKey: path)
                    }
                }
            }
        }
    }

    /// The icon, which leans towards the pointer.
    private final class Tilt: NSView {
        private let picture = CALayer()
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            picture.contents = NSApp.applicationIconImage
            picture.contentsGravity = .resizeAspect
            picture.shadowColor = NSColor(srgbRed: 0.05, green: 0.02, blue: 0.2, alpha: 1).cgColor
            (picture.shadowOpacity, picture.shadowRadius, picture.shadowOffset) = (0.6, 18, CGSize(width: 0, height: -10))
            layer?.addSublayer(picture)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var mouseDownCanMoveWindow: Bool { true }
        override func layout() {
            super.layout()
            picture.bounds = bounds
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
            picture.contentsScale = window?.backingScaleFactor ?? 2
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: -40, dy: -30), options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp], owner: self))
        }
        override func mouseMoved(with e: NSEvent) {
            guard StateView.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let p = convert(e.locationInWindow, from: nil), x = (p.x - bounds.midX) / bounds.width, y = (p.y - bounds.midY) / bounds.height
            var t = CATransform3DIdentity
            t.m34 = -1 / 420
            t = CATransform3DRotate(t, x * 0.5, 0, 1, 0)
            t = CATransform3DRotate(t, -y * 0.5, 1, 0, 0)
            lean(CATransform3DScale(t, 1.05, 1.05, 1), 0.12)
        }
        override func mouseExited(with _: NSEvent) { lean(CATransform3DIdentity, 0.5) }
        private func lean(_ t: CATransform3D, _ secs: Double) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(secs)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            picture.transform = t
            CATransaction.commit()
        }
    }
}

import AppKit

private extension NSTextField {
    /// What the text takes; the cell keeps a margin of its own on both sides.
    var needed: CGFloat { ceil(attributedStringValue.size().width) + 6 }
}

/// Behind the title bar: the terminal's background, with the tab's colour
/// running out to the right.
final class HeaderWash: NSView {
    private let wash = CAGradientLayer(), line = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        recolour()
        for g in [wash, line] {
            (g.startPoint, g.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
            layer?.addSublayer(g)
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    func recolour() { layer?.backgroundColor = Ghostty.shared.dark.cgColor }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        line.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 1)
        CATransaction.commit()
    }

    func set(_ c: NSColor, strong: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(StateView.animates ? 0.3 : 0)
        wash.colors = [c.withAlphaComponent(strong ? 0.34 : 0.14).cgColor, c.withAlphaComponent(strong ? 0.10 : 0.04).cgColor, c.withAlphaComponent(0).cgColor]
        wash.locations = [0, 0.45, 1]
        line.colors = [c.withAlphaComponent(strong ? 0.8 : 0.35).cgColor, c.withAlphaComponent(0.08).cgColor]
        CATransaction.commit()
    }
}

/// The tab in use, in the title bar: what the sidebar says of it, with more
/// room. A split shows its parts, whose own bars tell the rest.
final class Header: NSTitlebarAccessoryViewController {
    struct Part: Equatable {
        let id: Int, kind: Agent, look: StateView.Look, name: String
        let inUse: Bool
    }

    struct Model: Equatable {
        var name = "", sub = ""
        /// Of a space with nothing in it.
        var icon = ""
        var parts: [Part] = []
        /// Which part the sign is about, and its words.
        var sign = "", about: Int?, look = StateView.Look()
        var folder = "", git = "", lock = ""
        var color = "", tint = NSColor.controlAccentColor
    }

    private final class Bar: NSView {
        weak var header: Header?
        override var isFlipped: Bool { true }
        override func layout() {
            super.layout()
            header?.place()
        }
        override func menu(for _: NSEvent) -> NSMenu? {
            header?.onMenu()
            return nil
        }
    }

    /// A small rounded button: folder, branch, state.
    private final class Chip: NSView {
        let text = NSTextField(labelWithString: ""), image = NSImageView(), state = StateView()
        var onPress: (() -> Void)?
        private var over = false, fill = NSColor.white
        private var base: CGFloat { state.isHidden ? 0.07 : 0.24 }

        init(_ symbol: String?) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 11
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = false
            text.font = .systemFont(ofSize: 11, weight: .medium)
            text.textColor = symbol == nil ? .labelColor : .secondaryLabelColor
            text.lineBreakMode = symbol == "folder" ? .byTruncatingHead : .byTruncatingTail
            image.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
            image.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            image.contentTintColor = .secondaryLabelColor
            state.isHidden = symbol != nil
            image.isHidden = symbol == nil
            for v in [image, state, text] as [NSView] { addSubview(v) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            color()
        }

        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        var width: CGFloat { text.needed + 33 }

        override func layout() {
            super.layout()
            image.frame = NSRect(x: 8, y: 4, width: 14, height: 14)
            state.frame = NSRect(x: 4, y: 3, width: 16, height: 16)
            text.frame = NSRect(x: 25, y: 4, width: max(bounds.width - 33, 0), height: 14)
        }

        func set(_ t: String, _ c: NSColor = .white, tip: String = "") {
            if text.stringValue != t { text.stringValue = t }
            toolTip = tip.isEmpty ? nil : tip
            setAccessibilityLabel(tip.isEmpty ? t : t + ", " + tip)
            fill = c
            color()
        }

        private func color() { layer?.backgroundColor = fill.withAlphaComponent(base + (over && onPress != nil ? 0.10 : 0)).cgColor }
        override func mouseEntered(with _: NSEvent) { over = true; color() }
        override func mouseExited(with _: NSEvent) { over = false; color() }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onPress?() } }
        override func accessibilityPerformPress() -> Bool { onPress?(); return onPress != nil }
    }

    /// The tile of an agent; in a split it leads to its part.
    private final class Tile: NSView {
        let image = NSImageView(), dot = StateView(small: true)
        var onPress: () -> Void = {}
        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = false
            addSubview(image)
            addSubview(dot)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func layout() {
            super.layout()
            image.frame = bounds
            dot.frame = NSRect(x: bounds.width - 5, y: -3, width: 8, height: 8)
        }
        override func mouseDown(with _: NSEvent) { onPress() }
    }

    let wash = HeaderWash()
    private let bar = Bar(), name = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: "")
    private let sign = Chip(nil), lock = Chip("lock.fill"), folder = Chip("folder"), git = Chip("arrow.triangle.branch"), row = NSStackView()
    private var tiles: [Tile] = [], gauges: [Gauge] = []
    private(set) var model = Model()
    var onMenu: () -> Void = {}
    var onPart: (Int) -> Void = { _ in }, onName: () -> Void = {}, onFolder: () -> Void = {}, onGit: () -> Void = {}

    init() {
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .right
        row.spacing = 14
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        for l in [name, sub] { l.lineBreakMode = .byTruncatingTail }
        name.toolTip = "Double-click to name and colour it (⌘R)"
        let twice = NSClickGestureRecognizer(target: self, action: #selector(named))
        twice.numberOfClicksRequired = 2
        name.addGestureRecognizer(twice)
        sign.onPress = { [weak self] in if let self, let id = self.model.about { self.onPart(id) } }
        folder.onPress = { [weak self] in self?.onFolder() }
        git.onPress = { [weak self] in self?.onGit() }
        for v in [name, sub, sign, lock, folder, git, row] as [NSView] { bar.addSubview(v) }
        bar.header = self
        bar.frame = NSRect(x: 0, y: 0, width: 600, height: 40)
        view = bar
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func named() { onName() }

    /// As wide as the terminals below; `left` keeps clear of the window's buttons.
    func fit(_ width: CGFloat, left: CGFloat) {
        guard bar.frame.width != width || self.left != left else { return }
        self.left = left
        bar.setFrameSize(NSSize(width: max(width, 1), height: bar.frame.height))
        bar.needsLayout = true
    }
    private var left: CGFloat = 0

    func set(_ m: Model, _ s: Session?, _ l: Layout) {
        measure(s, l)
        guard m != model else { return }
        model = m
        name.stringValue = m.name
        sub.stringValue = m.sub
        let count = m.parts.isEmpty ? 1 : min(m.parts.count, 5)
        while tiles.count > count { tiles.removeLast().removeFromSuperview() }
        while tiles.count < count {
            tiles.append(Tile())
            bar.addSubview(tiles.last!)
        }
        let size: CGFloat = m.parts.count > 1 ? 20 : 26
        for (i, t) in tiles.enumerated() {
            guard m.parts.indices.contains(i) else {
                t.image.image = Icon.image(m.icon, 22, m.tint)
                t.dot.set(.init())
                t.toolTip = nil
                t.onPress = {}
                continue
            }
            let p = m.parts[i]
            t.image.image = p.kind.badge(size)
            t.alphaValue = p.inUse || m.parts.count == 1 ? 1 : 0.55
            // One alone has the sign next to it.
            t.dot.set(m.parts.count > 1 && p.look.doing.needs ? p.look : .init())
            t.toolTip = m.parts.count > 1 ? p.name : p.kind.title
            t.onPress = { [weak self] in self?.onPart(p.id) }
        }
        sign.isHidden = m.sign.isEmpty
        sign.state.set(m.look)
        sign.set(m.sign, m.look.doing == .working ? NSColor.white.withAlphaComponent(1) : m.look.doing.color)
        lock.set(m.lock, .systemGreen, tip: "It asks for a password. Other apps cannot listen to the keyboard now.")
        folder.set(m.folder == "~" || m.folder == "/" ? m.folder : (m.folder as NSString).lastPathComponent, tip: m.folder + "\nShow in Finder")
        git.set(m.git, tip: "Show the changes")
        wash.set(Tint.color(m.color) ?? m.tint, strong: !m.parts.isEmpty)
        bar.needsLayout = true
    }

    private func measure(_ s: Session?, _ l: Layout) {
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
        if gauges.count != all.count { bar.needsLayout = true }
        while gauges.count > all.count { gauges.removeLast().removeFromSuperview() }
        while gauges.count < all.count {
            gauges.append(Gauge())
            row.addArrangedSubview(gauges.last!)
        }
        for (g, a) in zip(gauges, all) { g.set(a.0, a.1, a.2) }
    }

    /// What does not fit goes, the least needed first: folder, branch, gauges.
    fileprivate func place() {
        let h = bar.bounds.height, mid = h / 2
        var x = left + 12, right = bar.bounds.width - 14
        let size: CGFloat = model.parts.count > 1 ? 20 : 26
        for t in tiles {
            t.frame = NSRect(x: x, y: mid - size / 2, width: size, height: size)
            x += size + (model.parts.count > 1 ? 5 : 0)
        }
        x += model.parts.count > 1 ? 5 : 9
        let title = name.needed, signs = sign.isHidden ? 0 : sign.width + 8
        // The name and its sign come first, then a little of the line below.
        let least = x + max(min(title, 260) + signs, 120)
        let wide = gauges.isEmpty ? 0 : row.fittingSize.width
        row.isHidden = gauges.isEmpty || right - wide - 12 < least
        if !row.isHidden {
            row.frame = NSRect(x: right - wide, y: mid - 10, width: wide, height: 20)
            right -= wide + 14
        }
        for (c, t) in [(lock, model.lock), (git, model.git), (folder, model.folder)] {
            let w = min(c.width, 220)
            c.isHidden = t.isEmpty || right - w - 12 < least + 60
            if !c.isHidden {
                c.frame = NSRect(x: right - w, y: mid - 11, width: w, height: 22)
                right -= w + 6
            }
        }
        let room = max(right - x - 8, 0), shown = min(title, max(room - signs, 0)), one = model.sub.isEmpty
        name.frame = NSRect(x: x, y: one ? mid - 9 : mid - 17, width: shown, height: 17)
        sub.frame = NSRect(x: x, y: mid, width: min(room, sub.needed), height: 15)
        sub.isHidden = one
        // Next to both lines, so it is as easy to hit as it is to see.
        let lines = max(shown, sub.isHidden ? 0 : min(sub.frame.width, max(room - signs, 0)))
        if signs > 0 { sub.frame.size.width = min(sub.frame.width, max(room - signs, 0)) }
        sign.frame = NSRect(x: x + lines + 10, y: mid - 11, width: min(sign.width, max(room - lines - 10, 0)), height: 22)
    }
}

extension Controller {
    /// What the header says of the tab in use.
    func headline() -> Header.Model {
        var m = Header.Model()
        m.tint = tint
        guard let t = tab else {
            (m.name, m.icon, m.color) = (current?.name ?? "gmux", current?.icon ?? "circle", current?.color ?? "")
            m.sub = "No sessions"
            return m
        }
        let all = t.sessions.compactMap(session), s = focused.flatMap(session) ?? all.first
        m.name = title(t)
        m.color = t.color
        m.parts = all.map { .init(id: $0.id, kind: $0.kind, look: look($0), name: "\($0.name) · \($0.detail)", inUse: $0.id == s?.id) }
        if let s {
            m.folder = s.hidden ?? false ? "" : s.folder
            m.git = s.git
            m.lock = s.secret ?? false ? "Password" : ""
        }
        let group = world.layout.group(of: t.id).map { [$0.name] } ?? []
        if t.isSplit {
            let working = all.filter { $0.doing == .working }.count
            m.sub = (group + ["\(all.count) sessions", working > 0 ? "\(working) working" : ""]).filter { !$0.isEmpty }.joined(separator: "  ·  ")
            // The one that needs someone the most.
            if let x = all.filter({ look($0).doing.needs }).max(by: { look($0).doing.rank < look($1).doing.rank }) { (m.sign, m.about, m.look) = (x.name + " " + x.words, x.id, look(x)) }
        } else if let s {
            let d = look(s).doing, said = s.message ?? ""
            let what = (d.needs || d == .working) && !said.isEmpty ? said : s.title == s.name ? "" : s.title
            m.sub = (group + [s.label, s.model ?? "", what]).filter { !$0.isEmpty }.joined(separator: "  ·  ")
            if d.needs || d == .working {
                m.sign = (d == .working ? s.progress.map { "\($0)%" } ?? "Working" : s.words.prefix(1).uppercased() + s.words.dropFirst()) + (s.ago.isEmpty ? "" : " · " + s.ago)
                (m.about, m.look) = (s.id, look(s))
            }
        }
        return m
    }

    func setUpHeader() {
        header.onPart = { [weak self] in self?.select(session: $0) }
        header.onName = { [weak self] in self?.style.open(self?.tab == nil ? .space : self?.tab?.isSplit == true ? .split : .session) }
        header.onFolder = { [weak self] in if let s = self?.focused.flatMap({ self?.session($0) }) { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) } }
        header.onGit = { [weak self] in if let self, let s = self.focused.flatMap(self.session) { self.showChanges(s) } }
        header.onMenu = { [weak self] in
            guard let self, let t = self.tab else { return }
            if let id = self.focused { self.menuSession(id, tab: t) } else { self.menuTab(t) }
        }
        stage.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: stage, queue: nil) { [weak self] _ in self?.fitHeader() }
    }

    func fitHeader() {
        guard let window else { return }
        let x = stage.convert(NSPoint.zero, to: nil).x
        header.fit(window.frame.width - max(x, 0), left: x < 80 ? 84 - max(x, 0) : 0)
    }
}

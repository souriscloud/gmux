import AppKit

/// Every session of every space at once, by what it needs: what it does, what
/// it said last. Text only, in place of the terminals; those stay as they are.
final class Overview: NSView {
    private unowned let c: Controller
    private let scroll = NSScrollView(), body = Body(), title = NSTextField(labelWithString: "Overview"), sum = NSTextField(labelWithString: ""), hint = KeyCaps(), light = About.Light()
    private var tiles: [Int: Tile] = [:], heads: [Part: NSTextField] = [:]
    /// What they said last, by session.
    private var texts: [Int: String] = [:]
    private var asked = "", asking = false
    private(set) var order: [Int] = [], chosen: Int?
    var isOpen: Bool { !isHidden }

    enum Part: Int, CaseIterable {
        case needs, working, finished, limit, quiet
        var title: String { ["Needs you", "Working", "Finished", "Waiting for a usage limit", "Quiet"][rawValue] }

        static func of(_ s: Session) -> Part {
            s.isLimited ? .limit : s.doing.blocked || s.wonders || s.marked ?? false || s.doing == .error ? .needs : s.doing == .working ? .working : s.doing == .done ? .finished : .quiet
        }
    }

    private final class Body: NSView { override var isFlipped: Bool { true } }

    init(_ c: Controller) {
        self.c = c
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.075, green: 0.062, blue: 0.15, alpha: 1).cgColor
        title.font = Help.rounded(24, .bold)
        title.textColor = .white
        sum.font = .systemFont(ofSize: 13)
        sum.textColor = Glass.soft
        sum.lineBreakMode = .byTruncatingTail
        sum.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.set("←→↑↓ choose ⏎ go there ␣ answer esc back", words: true)
        hint.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        scroll.documentView = body
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        for v in [light, scroll, title, sum, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            light.topAnchor.constraint(equalTo: topAnchor), light.bottomAnchor.constraint(equalTo: bottomAnchor), light.leadingAnchor.constraint(equalTo: leadingAnchor), light.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Overview.edge), title.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Overview.edge), hint.centerYAnchor.constraint(equalTo: title.centerYAnchor), hint.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 16),
            sum.leadingAnchor.constraint(equalTo: title.leadingAnchor), sum.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 3), sum.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Overview.edge),
            scroll.topAnchor.constraint(equalTo: sum.bottomAnchor, constant: 10), scroll.bottomAnchor.constraint(equalTo: bottomAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Overview of all sessions")
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with _: NSEvent) { window?.makeFirstResponder(self) }
    private static let edge: CGFloat = 24, gap: CGFloat = 12

    func open() {
        guard !isOpen else { return }
        isHidden = false
        (asked, chosen) = ("", nil)
        c.lock()
        c.stage.away = true
        c.header.view.isHidden = true
        c.sidebar.update()
        update()
        scroll.contentView.scroll(to: .zero)
        window?.makeFirstResponder(self)
        Glass.pop(body)
    }

    func close() {
        guard isOpen else { return }
        isHidden = true
        // Read once, it is old.
        c.gone = nil
        c.stage.away = false
        c.header.view.isHidden = false
        c.sidebar.update()
        // Nothing of it is kept while nobody looks.
        tiles.values.forEach { $0.removeFromSuperview() }
        (tiles, texts, order) = ([:], [:], [])
        if window?.firstResponder === self || window?.firstResponder === window { c.stage.refocus() }
    }

    func update() {
        guard isOpen else { return }
        light.tone(c.tint)
        let all = c.world.sessions
        fetch(all)
        for (id, t) in tiles where !all.contains(where: { $0.id == id }) {
            t.removeFromSuperview()
            tiles[id] = nil
        }
        for s in all {
            let t = tiles[s.id] ?? Tile()
            if tiles[s.id] == nil {
                tiles[s.id] = t
                t.onPress = { [weak self] in self?.go(s.id) }
                body.addSubview(t)
            }
            t.set(s, c.look(s), space: c.world.layout.space(of: c.world.layout.tab(with: s.id)?.id), text: words(s), small: Part.of(s) == .quiet)
        }
        sum.stringValue = summary(all)
        lay()
    }

    /// A tab that is locked says nothing here either.
    private func words(_ s: Session) -> String {
        if s.hidden ?? false || c.isPrivate(s.id) { return "Private" }
        if let u = s.unlock, !u.isEmpty, c.unlock.isVisible { return "Asks 1Password: " + u }
        if s.doing.blocked || s.doing == .error, let m = s.message, !m.isEmpty { return m }
        if let t = texts[s.id], !t.isEmpty { return t }
        return s.title.isEmpty || s.title == s.name ? s.folder : s.title
    }

    private func summary(_ all: [Session]) -> String {
        let n = Dictionary(grouping: all, by: Part.of).mapValues(\.count)
        func say(_ p: Part, _ one: String, _ many: String) -> String? { n[p].map { "\($0) \($0 == 1 ? one : many)" } }
        let now = [say(.needs, "needs you", "need you"), say(.working, "works", "work"), say(.finished, "is finished", "are finished"), say(.limit, "waits for a limit", "wait for a limit"), say(.quiet, "is quiet", "are quiet")].compactMap { $0 }.joined(separator: "  ·  ")
        guard let (from, to) = c.gone else { return now }
        let news = all.filter { $0.doing.needs && Double($0.since ?? 0) >= from }, done = news.filter { Part.of($0) == .finished }.count, need = news.filter { Part.of($0) == .needs }.count
        let m = Int(to - from) / 60, away = m < 60 ? "\(m) min" : "\(m / 60) h" + (m % 60 > 0 && m < 600 ? " \(m % 60) min" : "")
        let what = [done > 0 ? "\(done) finished" : nil, need > 0 ? "\(need) began to wait for you" : nil].compactMap { $0 }.joined(separator: ", ")
        return now + "      While you were away (\(away)): " + (what.isEmpty ? "nothing new" : what)
    }

    /// Only when somebody has started or stopped, and one at a time.
    private func fetch(_ all: [Session]) {
        let key = all.map { "\($0.id) \($0.state ?? "") \($0.since ?? 0) \($0.asks ?? false)" }.joined(separator: ",")
        guard key != asked, !asking else { return }
        (asked, asking) = (key, true)
        Service.ask(["do": "overview"]) { [weak self] r in
            guard let self else { return }
            asking = false
            for e in r?["value"] as? [[String: Any]] ?? [] { if let id = e["id"] as? Int { texts[id] = e["text"] as? String } }
            // Its last words can come a moment after it stopped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, isOpen, Controller.test == nil || window != nil else { return }
                if c.world.sessions.contains(where: { $0.doing == .working || Int(Date().timeIntervalSince1970) - ($0.since ?? 0) < 6 }) { asked = "" }
            }
            update()
        }
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        if isOpen { lay() }
    }

    private func lay() {
        hint.isHidden = bounds.width < 620
        let w = max(bounds.width - 2 * Overview.edge, 200), n = max(1, Int((w + Overview.gap) / (290 + Overview.gap))), tile = ((w - CGFloat(n - 1) * Overview.gap) / CGFloat(n)).rounded(.down)
        let parts = Dictionary(grouping: c.world.sessions, by: Part.of)
        // Small groups share a row.
        var y: CGFloat = 4, col = 0, below: CGFloat = 0
        order = []
        for p in Part.allCases {
            let list = (parts[p] ?? []).sorted { p == .quiet ? ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) : ($0.doing.blocked ? 0 : 1, $0.since ?? 0, $0.id) < ($1.doing.blocked ? 0 : 1, $1.since ?? 0, $1.id) }
            heads[p]?.isHidden = list.isEmpty
            guard !list.isEmpty else { continue }
            let h = heads[p] ?? NSTextField(labelWithString: "")
            if heads[p] == nil {
                h.font = Help.rounded(13, .bold)
                h.textColor = Glass.soft
                heads[p] = h
                body.addSubview(h)
            }
            h.stringValue = "\(p.title)  \(list.count)"
            if col > 0, col + list.count > n || p == .quiet { (y, col, below) = (below, 0, 0) }
            let x = Overview.edge + CGFloat(col) * (tile + Overview.gap), high: CGFloat = p == .quiet ? 52 : 126
            for (i, s) in list.enumerated() {
                tiles[s.id]?.frame = NSRect(x: x + CGFloat(i % n) * (tile + Overview.gap), y: y + 26 + CGFloat(i / n) * (high + Overview.gap), width: tile, height: high)
                order.append(s.id)
            }
            h.frame = NSRect(x: x, y: y, width: CGFloat(min(list.count, n)) * (tile + Overview.gap) - Overview.gap, height: 18)
            below = max(below, y + 26 + CGFloat((list.count + n - 1) / n) * (high + Overview.gap) + 12)
            col = list.count < n ? col + list.count : n
        }
        y = below
        body.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y, scroll.contentView.bounds.height))
        if chosen.map(order.contains) != true { chosen = order.first }
        mark()
    }

    private func mark() { for (id, t) in tiles { t.choose(id == chosen, c.tint) } }

    private func go(_ id: Int) {
        close()
        c.present(id)
    }

    /// The nearest one in that direction.
    func move(_ dx: CGFloat, _ dy: CGFloat) {
        guard let from = chosen.flatMap({ tiles[$0]?.frame }) else { return }
        let to = order.compactMap { id in tiles[id].map { (id, $0.frame) } }.filter { _, f in
            dx > 0 ? f.minX >= from.maxX && f.minY < from.maxY && f.maxY > from.minY : dx < 0 ? f.maxX <= from.minX && f.minY < from.maxY && f.maxY > from.minY : dy > 0 ? f.minY >= from.maxY : f.maxY <= from.minY
        }.min { a, b in
            func far(_ f: NSRect) -> CGFloat { dx != 0 ? abs(f.midX - from.midX) : abs(f.midY - from.midY) * 10 + abs(f.minX - from.minX) }
            return far(a.1) < far(b.1)
        }
        guard let to else { return }
        chosen = to.0
        mark()
        body.scrollToVisible(to.1.insetBy(dx: 0, dy: -34))
    }

    func press(_ k: String) {
        switch k {
        case "esc": close()
        case "go": if let id = chosen { go(id) }
        case "answer": if let id = chosen { c.answer(id) }
        default: break
        }
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: press("esc")
        case 36, 76: press("go")
        case 49: press("answer")
        case 123: move(-1, 0)
        case 124: move(1, 0)
        case 125: move(0, 1)
        case 126: move(0, -1)
        default: break      // never to the terminal behind it
        }
    }

    /// For the self-test.
    func said(_ id: Int) -> String { tiles[id]?.words ?? "" }
    func part(_ id: Int) -> String { c.session(id).map { Part.of($0).title } ?? "" }
    var line: String { sum.stringValue }

    /// One session.
    private final class Tile: NSView {
        private let badge = NSImageView(), state = StateView(), name = NSTextField(labelWithString: ""), now = NSTextField(labelWithString: ""), text = NSTextField(wrappingLabelWithString: ""), foot = NSTextField(labelWithString: ""), space = NSImageView(), stopped = NSImageView(image: NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil) ?? NSImage())
        private var small = false
        var onPress: () -> Void = {}
        var words: String { [name.stringValue, now.stringValue, text.stringValue, foot.stringValue].joined(separator: "|") }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 14
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            name.font = Help.rounded(14, .bold)
            name.textColor = .white
            now.font = .systemFont(ofSize: 11.5)
            text.font = .systemFont(ofSize: 12)
            text.textColor = .white.withAlphaComponent(0.82)
            text.maximumNumberOfLines = 3
            text.cell?.truncatesLastVisibleLine = true
            text.isSelectable = false
            foot.font = .systemFont(ofSize: 11)
            foot.textColor = Glass.faint
            for t in [name, now, foot] { t.lineBreakMode = .byTruncatingTail }
            stopped.contentTintColor = .systemOrange
            for v in [badge, state, stopped, name, now, text, foot, space] as [NSView] { addSubview(v) }
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func hitTest(_ p: NSPoint) -> NSView? { superview.map { bounds.contains(convert(p, from: $0)) } ?? false ? self : nil }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onPress() } }
        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }

        func set(_ s: Session, _ look: StateView.Look, space sp: Space?, text t: String, small: Bool) {
            self.small = small
            badge.image = s.kind.badge(26)
            state.set(look)
            stopped.isHidden = small || !s.isLimited
            name.stringValue = s.name
            let w = s.words
            now.stringValue = small ? t : w.prefix(1).uppercased() + w.dropFirst() + (s.ago.isEmpty ? "" : " · " + s.ago)
            now.textColor = small || s.doing == .working || s.doing == .idle ? Glass.soft : s.color
            text.stringValue = small ? "" : t
            let private_ = s.hidden ?? false
            foot.stringValue = small ? "" : [sp?.name, private_ || s.git.isEmpty ? nil : s.git, s.context.map { "\($0)% full" }].compactMap { $0 }.joined(separator: "  ·  ")
            space.image = sp.map { Icon.image($0.icon, 13, Tint.color($0.color) ?? .white) }
            toolTip = small ? [sp?.name, s.ago].compactMap { $0 }.joined(separator: " · ") : nil
            setAccessibilityLabel(words.replacingOccurrences(of: "|", with: ", "))
            needsLayout = true
        }

        func choose(_ on: Bool, _ tint: NSColor) {
            layer?.backgroundColor = (on ? tint.withAlphaComponent(0.26) : NSColor.white.withAlphaComponent(0.06)).cgColor
            layer?.borderColor = (on ? tint.withAlphaComponent(0.85) : NSColor.white.withAlphaComponent(0.1)).cgColor
        }

        override func layout() {
            super.layout()
            let w = bounds.width
            badge.frame = NSRect(x: 12, y: 12, width: 26, height: 26)
            space.frame = NSRect(x: w - 27, y: 12, width: 15, height: 15)
            name.frame = NSRect(x: 47, y: 9, width: w - 47 - 34, height: 18)
            state.isHidden = small || !stopped.isHidden
            for v in [state, stopped] { v.frame = NSRect(x: 47, y: 28, width: 12, height: 12) }
            now.frame = NSRect(x: small ? 47 : 64, y: 26, width: w - (small ? 47 : 64) - 12, height: 16)
            text.frame = NSRect(x: 12, y: 49, width: w - 24, height: 48)
            foot.frame = NSRect(x: 12, y: 102, width: w - 24, height: 15)
        }
    }
}

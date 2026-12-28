import AppKit
import Carbon.HIToolbox

/// One thing a key does, as the menus say it; so this can never be out of date.
struct Shortcut {
    let title: String, section: String, key: String, mods: NSEvent.ModifierFlags

    static func all() -> [Shortcut] {
        (NSApp.mainMenu?.items ?? []).flatMap { holder -> [Shortcut] in
            guard let m = holder.submenu else { return [] }
            return m.items.compactMap { i in
                let mods = i.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
                // macOS adds some of its own.
                guard !i.keyEquivalent.isEmpty, i.action != nil, !mods.isEmpty, !i.keyEquivalentModifierMask.contains(.function), i.action != #selector(NSApplication.orderFrontCharacterPalette(_:)) else { return nil }
                // Written as the sign, typed with Shift.
                return i.keyEquivalent == "?" ? Shortcut(title: i.title, section: m.title, key: "/", mods: mods.union(.shift)) : Shortcut(title: i.title, section: m.title, key: i.keyEquivalent.lowercased(), mods: mods)
            }
        }
    }

    static func glyph(_ k: String) -> String {
        switch k.unicodeScalars.first.map({ Int($0.value) }) {
        case NSLeftArrowFunctionKey: "←"
        case NSRightArrowFunctionKey: "→"
        case NSUpArrowFunctionKey: "↑"
        case NSDownArrowFunctionKey: "↓"
        case 13: "⏎"
        case 32: "Space"
        default: k.uppercased()
        }
    }

    static func signs(_ m: NSEvent.ModifierFlags) -> [String] {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { m.contains($0.0) }.map(\.1)
    }
    var caps: [String] { Shortcut.signs(mods) + [Shortcut.glyph(key)] }

    static func color(_ section: String) -> NSColor {
        switch section {
        case "Session": NSColor(srgbRed: 0.58, green: 0.50, blue: 1.00, alpha: 1)
        case "Edit": NSColor(srgbRed: 0.36, green: 0.66, blue: 1.00, alpha: 1)
        case "Space": NSColor(srgbRed: 0.98, green: 0.52, blue: 0.76, alpha: 1)
        case "Split": NSColor(srgbRed: 0.32, green: 0.83, blue: 0.76, alpha: 1)
        case "Go": NSColor(srgbRed: 1.00, green: 0.67, blue: 0.35, alpha: 1)
        default: NSColor(srgbRed: 0.76, green: 0.78, blue: 0.90, alpha: 1)
        }
    }

    /// Tab 1 to Tab 9 are one line.
    static func lines(_ all: [Shortcut]) -> [(title: String, caps: [String], section: String)] {
        all.compactMap { s in
            guard let n = Int(s.key), s.title.hasSuffix(" \(n)") else { return (s.title, s.caps, s.section) }
            return n == 1 ? (s.title.dropLast(2) + " 1 to 9", signs(s.mods) + ["1 … 9"], s.section) : nil
        }
    }
}

/// Help: topics on the left, pages on the right, and the shortcuts as a keyboard,
/// as a list and to practise.
final class Help: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    enum Way: Int { case keyboard, list, practice }

    private final class Panel: NSWindow {
        override func cancelOperation(_: Any?) { performClose(nil) }
    }
    fileprivate final class Column: NSStackView { override var isFlipped: Bool { true } }

    private unowned let c: Controller
    private let window = Panel(contentRect: NSRect(x: 0, y: 0, width: 1110, height: 660), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
    private let light = About.Light(), search = NSSearchField(), topics = Column(), page = Column(), scroll = NSScrollView()
    private let ways = NSSegmentedControl(labels: ["Keyboard", "List", "Practice"], trackingMode: .selectOne, target: nil, action: nil)
    private let board = Keyboard()
    private var rows: [Row] = [], monitor: Any?
    private(set) var topic = "welcome", way = Way.keyboard
    // Practice.
    private var asked: Shortcut?, misses = 0, streak = 0
    private let question = NSTextField(labelWithString: ""), verdict = NSTextField(labelWithString: "")

    static let soft = NSColor.white.withAlphaComponent(0.72), lilac = NSColor(srgbRed: 0.76, green: 0.71, blue: 1, alpha: 1)
    var isVisible: Bool { window.isVisible }
    var number: Int { window.windowNumber }
    /// What is to be seen, for tests and programs.
    var words: String { topic + (topic == "keys" ? " \(["keyboard", "list", "practice"][way.rawValue])" : "") }
    var said: String { board.said }

    static func rounded(_ pt: CGFloat, _ w: NSFont.Weight) -> NSFont {
        let f = NSFont.systemFont(ofSize: pt, weight: w)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pt) } ?? f
    }

    init(_ c: Controller) {
        self.c = c
        super.init()
        window.title = "gmux Help"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        window.contentMinSize = NSSize(width: 1110, height: 560)
        window.collectionBehavior = [.fullScreenNone]

        search.placeholderString = "Search help"
        search.delegate = self
        search.controlSize = .large
        for s in [topics, page] {
            s.orientation = .vertical
            s.alignment = .leading
        }
        topics.spacing = 2
        page.spacing = 14
        page.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 28, right: 0)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = page
        ways.target = self
        ways.action = #selector(turn)
        ways.controlSize = .large
        way = Way(rawValue: Controller.defaults.integer(forKey: "shortcutView")) ?? .keyboard

        let side = NSView(), body = NSView()
        side.wantsLayer = true
        side.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        for v in [light, side, scroll] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(v) }
        for v in [search, topics] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; side.addSubview(v) }
        page.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            light.topAnchor.constraint(equalTo: body.topAnchor), light.bottomAnchor.constraint(equalTo: body.bottomAnchor), light.leadingAnchor.constraint(equalTo: body.leadingAnchor), light.trailingAnchor.constraint(equalTo: body.trailingAnchor),
            side.topAnchor.constraint(equalTo: body.topAnchor), side.bottomAnchor.constraint(equalTo: body.bottomAnchor), side.leadingAnchor.constraint(equalTo: body.leadingAnchor), side.widthAnchor.constraint(equalToConstant: 224),
            search.topAnchor.constraint(equalTo: side.topAnchor, constant: 48), search.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 14), search.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -14),
            topics.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 14), topics.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 10), topics.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: body.topAnchor, constant: 40), scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: side.trailingAnchor, constant: 32), scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -26),
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor), page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor), page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor, constant: -6),
        ])
        let glass = NSGlassEffectView(frame: window.contentLayoutRect)
        glass.cornerRadius = 26
        glass.tintColor = NSColor(srgbRed: 0.08, green: 0.06, blue: 0.18, alpha: 0.78)
        glass.contentView = body
        window.contentView = glass
        window.setContentSize(NSSize(width: 1110, height: 660))
        window.center()
    }

    // MARK: open and close

    func open(_ id: String? = nil, _ how: Way? = nil) {
        if let how { way = how }
        if let id, search.stringValue != "" { search.stringValue = ""; _ = id }
        list()
        show(id ?? topic)
        if !window.isVisible, c.window.isVisible {
            let a = c.window.frame
            window.setFrameOrigin(NSPoint(x: (a.midX - window.frame.width / 2).rounded(), y: (a.midY - window.frame.height / 2).rounded()))
            if let s = c.window.screen { window.setFrame(window.constrainFrameRect(window.frame, to: s), display: false) }
        }
        if Controller.test == nil {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        } else { window.orderBack(nil) }
        window.makeFirstResponder(nil)
        light.moves = StateView.animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] e in self?.key(e) ?? false ? nil : e }
        }
    }

    func close() { window.close() }
    func windowWillClose(_: Notification) {
        light.moves = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
    func windowDidResignKey(_: Notification) { board.hold([]) }

    // MARK: topics

    private func list() {
        let q = search.stringValue
        topics.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows = Help.catalog.filter { $0.matches(q) }.map { t in Row(t) { [weak self] in self?.show(t.id) } }
        for r in rows {
            topics.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: topics.widthAnchor).isActive = true
        }
        if rows.isEmpty { topics.addArrangedSubview(Help.text("Nothing about that", 12.5, .regular, Help.soft)) }
        rows.forEach { $0.on = $0.topic.id == topic }
    }

    func controlTextDidChange(_: Notification) {
        list()
        // The page goes along with what is found.
        if topic == "keys", way == .list { show("keys") } else if !rows.contains(where: { $0.topic.id == topic }), let f = rows.first { show(f.topic.id) }
    }

    func show(_ id: String) {
        guard let t = Help.catalog.first(where: { $0.id == id }) else { return }
        topic = id
        rows.forEach { $0.on = $0.topic.id == id }
        page.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let head = NSStackView(), words = NSStackView(views: [Help.text(t.title, 26, .heavy, .white, round: true), Help.text(t.line, 13.5, .regular, Help.soft)])
        words.orientation = .vertical
        words.alignment = .leading
        words.spacing = 3
        let sign = NSImageView(image: NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil) ?? NSImage())
        sign.symbolConfiguration = .init(pointSize: 26, weight: .semibold)
        sign.contentTintColor = Help.lilac
        head.spacing = 14
        head.addView(sign, in: .leading)
        head.addView(words, in: .leading)
        add(head)
        if id == "keys" {
            ways.selectedSegment = way.rawValue
            head.addView(ways, in: .trailing)
            shortcuts()
        } else { t.blocks.forEach { add(block($0)) } }
        scroll.documentView?.scroll(.zero)
        guard StateView.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        page.wantsLayer = true
        let f = CABasicAnimation(keyPath: "opacity")
        (f.fromValue, f.toValue, f.duration) = (0, 1, 0.18)
        page.layer?.add(f, forKey: "in")
    }

    private func add(_ v: NSView, wide: Bool = true) {
        page.addArrangedSubview(v)
        if wide { v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
    }

    // MARK: blocks

    enum Block {
        /// Symbol, bold start, the rest.
        case points([(String, String, String)])
        case steps(String, [String])
        case code(String, [String])
        case note(String)
        case cards([String])
        case button(String, String, (Controller) -> Void)
        case agents

        var words: String {
            switch self {
            case let .points(p): p.map { $0.1 + " " + $0.2 }.joined(separator: " ")
            case let .steps(t, s), let .code(t, s): ([t] + s).joined(separator: " ")
            case let .note(t): t
            case let .button(t, d, _): t + " " + d
            case .cards: ""
            case .agents: "teach agents skill claude codex cursor antigravity"
            }
        }
    }

    struct Topic {
        let id: String, title: String, symbol: String, line: String, also: String, blocks: [Block]
        func matches(_ q: String) -> Bool {
            let all = ([title, line, also] + blocks.map(\.words) + (id == "keys" ? Shortcut.all().map(\.title) : [])).joined(separator: " ")
            return q.split(separator: " ").allSatisfy { all.localizedStandardContains($0) }
        }
    }

    static func text(_ s: String, _ pt: CGFloat, _ w: NSFont.Weight, _ color: NSColor, round: Bool = false) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = round ? rounded(pt, w) : .systemFont(ofSize: pt, weight: w)
        t.textColor = color
        t.isSelectable = false
        t.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        return t
    }

    fileprivate static func card(_ inside: [NSView], spacing: CGFloat = 13, tint: NSColor = .white) -> NSView {
        let v = Column(views: inside)
        v.orientation = .vertical
        v.alignment = .leading
        v.spacing = spacing
        v.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        v.wantsLayer = true
        v.layer?.cornerRadius = 18
        v.layer?.cornerCurve = .continuous
        v.layer?.backgroundColor = tint.withAlphaComponent(0.07).cgColor
        v.layer?.borderWidth = 1
        v.layer?.borderColor = tint.withAlphaComponent(0.13).cgColor
        for i in inside { i.widthAnchor.constraint(equalTo: v.widthAnchor, constant: -36).isActive = true }
        return v
    }

    private func line(_ first: NSView, _ width: CGFloat, _ then: NSView) -> NSView {
        let v = NSView()
        for x in [first, then] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            first.leadingAnchor.constraint(equalTo: v.leadingAnchor), first.topAnchor.constraint(equalTo: v.topAnchor, constant: 1), first.widthAnchor.constraint(equalToConstant: width),
            then.leadingAnchor.constraint(equalTo: first.trailingAnchor, constant: 12), then.trailingAnchor.constraint(equalTo: v.trailingAnchor), then.topAnchor.constraint(equalTo: v.topAnchor), then.bottomAnchor.constraint(equalTo: v.bottomAnchor),
            v.bottomAnchor.constraint(greaterThanOrEqualTo: first.bottomAnchor),
        ])
        return v
    }

    private func block(_ b: Block) -> NSView {
        switch b {
        case let .points(p):
            return Help.card(p.map { s, lead, rest in
                let i = NSImageView(image: NSImage(systemSymbolName: s, accessibilityDescription: nil) ?? NSImage())
                i.symbolConfiguration = .init(pointSize: 14, weight: .medium)
                i.contentTintColor = Help.lilac
                let t = Help.text("", 13, .regular, Help.soft), a = NSMutableAttributedString(string: lead + "  ", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
                a.append(NSAttributedString(string: rest, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: Help.soft]))
                t.attributedStringValue = a
                return line(i, 22, t)
            })
        case let .steps(title, s):
            return Help.card([Help.text(title, 13, .bold, Help.lilac, round: true)] + s.enumerated().map { n, t in
                line(Cap("\(n + 1)", small: true), 22, Help.text(t, 13, .regular, Help.soft))
            })
        case let .code(title, s):
            let t = Help.text(s.joined(separator: "\n"), 12, .regular, .white)
            t.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            t.isSelectable = true
            return Help.card([Help.text(title, 13, .bold, Help.lilac, round: true), t], spacing: 9)
        case let .note(t):
            return Help.card([Help.text(t, 13, .regular, .white)], tint: Help.lilac)
        case let .button(t, d, f):
            let b = Push(t) { [weak self] in if let c = self?.c { f(c) } }
            let r = NSStackView(views: [b, Help.text(d, 12.5, .regular, Help.soft)])
            r.spacing = 12
            return Help.card([r])
        case let .cards(ids):
            let all = ids.compactMap { id in Help.catalog.first { $0.id == id } }, grid = Column()
            grid.orientation = .vertical
            grid.spacing = 10
            for i in stride(from: 0, to: all.count, by: 3) {
                let r = NSStackView(views: all[i..<min(i + 3, all.count)].map { t in Tile(t) { [weak self] in self?.show(t.id) } })
                r.distribution = .fillEqually
                r.spacing = 10
                grid.addArrangedSubview(r)
                r.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
            }
            return grid
        case .agents:
            return teach()
        }
    }

    /// One line for each agent, and whether it knows gmux.
    private func teach() -> NSView {
        let known = Help.text("Looking…", 12.5, .regular, Help.soft)
        let b = Push("Teach My Agents") {}, off = Push("Forget") {}
        func look(_ args: [String]) {
            DispatchQueue.global(qos: .userInitiated).async {
                let r = Service.run(["skill"] + args)
                let now = args.isEmpty ? r : Service.run(["skill"])
                DispatchQueue.main.async { known.stringValue = (r.code == 0 ? "" : r.out + "\n") + now.out }
            }
        }
        b.does = { look(["install"]) }
        off.does = { look(["remove"]) }
        look([])
        let row = NSStackView(views: [b, off])
        row.spacing = 8
        let holder = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: holder.leadingAnchor), row.topAnchor.constraint(equalTo: holder.topAnchor), row.bottomAnchor.constraint(equalTo: holder.bottomAnchor)])
        return Help.card([
            Help.text("Let them know by themselves", 13, .bold, Help.lilac, round: true),
            Help.text("Puts a small skill named gmux where your agents look for skills. From then on they know what gmux is, and read the rest from the command when they need it.", 13, .regular, Help.soft),
            known, holder,
        ])
    }

    // MARK: shortcuts

    @objc private func turn() {
        way = Way(rawValue: ways.selectedSegment) ?? .keyboard
        if Controller.test == nil { Controller.defaults.set(way.rawValue, forKey: "shortcutView") }
        show("keys")
        window.makeFirstResponder(nil)
    }

    private func shortcuts() {
        switch way {
        case .keyboard:
            board.latch = .command
            board.onModifiers = nil
            add(board, wide: false)
            add(legend())
        case .list:
            let q = search.stringValue.split(separator: " "), all = Shortcut.lines(Shortcut.all()).filter { l in q.allSatisfy { (l.title + " " + l.section).localizedStandardContains($0) } }
            // Without a line that fits, the search was about something else.
            let lines = all.isEmpty ? Shortcut.lines(Shortcut.all()) : all
            var names: [String] = []
            for l in lines where !names.contains(l.section) { names.append(l.section) }
            var sides: [[NSView]] = [[], []], tall = [0, 0]
            for n in names {
                let mine = lines.filter { $0.section == n }, at = tall[0] <= tall[1] ? 0 : 1
                tall[at] += mine.count + 2
                sides[at].append(Help.card([Help.text(n, 13, .bold, Shortcut.color(n), round: true)] + mine.map { l in
                    let keys = NSStackView(views: l.caps.map { Cap($0) }), t = Help.text(l.title, 12.5, .regular, .white), v = NSView()
                    keys.spacing = 3
                    keys.setHuggingPriority(.init(700), for: .horizontal)
                    for x in [t, keys] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
                    NSLayoutConstraint.activate([
                        t.leadingAnchor.constraint(equalTo: v.leadingAnchor), t.centerYAnchor.constraint(equalTo: v.centerYAnchor), t.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -8),
                        keys.trailingAnchor.constraint(equalTo: v.trailingAnchor), keys.topAnchor.constraint(equalTo: v.topAnchor), keys.bottomAnchor.constraint(equalTo: v.bottomAnchor),
                    ])
                    return v
                }, spacing: 6, tint: Shortcut.color(n)))
            }
            let both = NSStackView(views: sides.filter { !$0.isEmpty }.map { s in
                // The shorter side ends in air, not in a card that is pulled long.
                let air = NSView()
                air.setContentHuggingPriority(.init(1), for: .vertical)
                let v = Column(views: s + [air])
                v.orientation = .vertical
                v.spacing = 12
                for x in s { x.widthAnchor.constraint(equalTo: v.widthAnchor).isActive = true }
                return v
            })
            both.alignment = .top
            both.distribution = .fillEqually
            both.spacing = 12
            add(both)
        case .practice:
            question.font = Help.rounded(24, .bold)
            question.textColor = .white
            verdict.font = .systemFont(ofSize: 13)
            verdict.textColor = Help.soft
            streak = 0
            add(Help.card([Help.text("Press the keys for", 12, .semibold, Help.lilac), question, verdict], spacing: 5, tint: Help.lilac))
            board.latch = []
            add(board, wide: false)
            ask()
        }
    }

    private func legend() -> NSView {
        var names: [String] = []
        for s in Shortcut.all() where !names.contains(s.section) { names.append(s.section) }
        let r = NSStackView(views: names.map { n in
            let dot = Help.text("● " + n, 11.5, .medium, Shortcut.color(n))
            dot.setContentCompressionResistancePriority(.required, for: .horizontal)
            return dot
        })
        r.spacing = 16
        r.addView(NSView(), in: .trailing)
        return r
    }

    private func ask() {
        let all = Shortcut.all().filter { !["Space 2", "Space 3", "Space 4"].contains($0.title) && Int($0.key) ?? 1 < 4 }
        asked = all.filter { $0.title != asked?.title }.randomElement()
        misses = 0
        question.stringValue = asked?.title ?? ""
        verdict.stringValue = streak == 0 ? "Nothing is carried out here, so just try." : "Right! \(streak) in a row."
        board.hint = nil
    }

    private func answer(_ s: Shortcut?, _ mods: NSEvent.ModifierFlags, _ key: String) {
        guard let want = asked else { return }
        if want.mods == mods, want.key == key {
            streak += 1
            board.praise()
            return ask()
        }
        (misses, streak) = (misses + 1, 0)
        verdict.stringValue = (s.map { "That is “\($0.title)”. " } ?? "Nothing is on that. ") + (misses > 1 ? "It is \(want.caps.joined(separator: " "))" : "Try again.")
        if misses > 1 { board.hint = want }
    }

    /// Keys go to the picture, and nothing is carried out; but for those that
    /// are typed into the search or close the window.
    func key(_ e: NSEvent) -> Bool {
        guard Controller.test != nil || e.window === window, topic == "keys", way != .list, !(window.firstResponder is NSText) else { return false }
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        if e.type == .flagsChanged {
            board.hold(mods)
            return false
        }
        if e.type == .keyUp { board.down = nil; return false }
        if e.keyCode == UInt16(kVK_Escape) || (mods == .command && way == .keyboard && board.letter(e.keyCode) == "w") { return false }
        if e.isARepeat { return true }
        board.hold(mods)
        board.down = e.keyCode
        let k = board.letter(e.keyCode), s = board.find(k, mods)
        if way == .practice { answer(s, mods, k) } else { board.tell(s, mods, k) }
        return true
    }

    // MARK: parts

    fileprivate final class Cap: NSView {
        init(_ t: String, small: Bool = false) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = small ? 11 : 6
            layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
            let l = NSTextField(labelWithString: t)
            l.font = Help.rounded(11.5, .semibold)
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
            let snug = widthAnchor.constraint(equalTo: l.widthAnchor, constant: 10)
            snug.priority = .init(600)
            NSLayoutConstraint.activate([
                snug, heightAnchor.constraint(equalToConstant: 22), l.centerYAnchor.constraint(equalTo: centerYAnchor), l.centerXAnchor.constraint(equalTo: centerXAnchor),
                widthAnchor.constraint(greaterThanOrEqualToConstant: 22), widthAnchor.constraint(greaterThanOrEqualTo: l.widthAnchor, constant: 10),
            ])
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    /// Lights up under the pointer.
    fileprivate class Hover: NSControl {
        var inside = false { didSet { paint() } }
        var does: () -> Void = {}
        func paint() {}
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
        }
        override func mouseEntered(with _: NSEvent) { inside = true }
        override func mouseExited(with _: NSEvent) { inside = false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { does() } }
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityPerformPress() -> Bool { does(); return true }
    }

    fileprivate final class Push: Hover {
        private let l: NSTextField
        init(_ t: String, _ f: @escaping () -> Void) {
            l = NSTextField(labelWithString: t)
            super.init(frame: .zero)
            does = f
            wantsLayer = true
            layer?.cornerRadius = 15
            layer?.borderWidth = 1
            l.font = .systemFont(ofSize: 12.5, weight: .semibold)
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
            NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 30), widthAnchor.constraint(equalToConstant: intrinsicContentSize.width), l.centerXAnchor.constraint(equalTo: centerXAnchor), l.centerYAnchor.constraint(equalTo: centerYAnchor)])
            setAccessibilityLabel(t)
            paint()
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: l.intrinsicContentSize.width + 30, height: 30) }
        override func paint() {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(inside ? 0.24 : 0.14).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        }
    }

    fileprivate final class Row: Hover {
        let topic: Topic
        var on = false { didSet { paint() } }
        private let sign = NSImageView(), l: NSTextField
        init(_ t: Topic, _ f: @escaping () -> Void) {
            topic = t
            l = NSTextField(labelWithString: t.title)
            super.init(frame: .zero)
            does = f
            wantsLayer = true
            layer?.cornerRadius = 9
            sign.image = NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)
            sign.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            l.lineBreakMode = .byTruncatingTail
            for v in [sign, l] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 32), sign.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), sign.widthAnchor.constraint(equalToConstant: 20), sign.centerYAnchor.constraint(equalTo: centerYAnchor),
                l.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 8), l.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6), l.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityLabel(t.title)
            paint()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func paint() {
            layer?.backgroundColor = (on ? Help.lilac.withAlphaComponent(0.26) : NSColor.white.withAlphaComponent(inside ? 0.09 : 0)).cgColor
            l.font = .systemFont(ofSize: 13, weight: on ? .semibold : .regular)
            l.textColor = on ? .white : Help.soft
            sign.contentTintColor = on ? .white : Help.lilac
        }
    }

    fileprivate final class Tile: Hover {
        init(_ t: Topic, _ f: @escaping () -> Void) {
            super.init(frame: .zero)
            does = f
            wantsLayer = true
            layer?.cornerRadius = 16
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            let i = NSImageView(image: NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil) ?? NSImage()), a = Help.text(t.title, 13.5, .semibold, .white), b = Help.text(t.line, 11.5, .regular, Help.soft)
            i.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
            i.contentTintColor = Help.lilac
            for v in [i, a, b] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 104), i.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15), i.topAnchor.constraint(equalTo: topAnchor, constant: 14),
                a.leadingAnchor.constraint(equalTo: i.leadingAnchor), a.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), a.topAnchor.constraint(equalTo: topAnchor, constant: 43),
                b.leadingAnchor.constraint(equalTo: i.leadingAnchor), b.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), b.topAnchor.constraint(equalTo: a.bottomAnchor, constant: 2),
            ])
            setAccessibilityLabel(t.title)
            paint()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func paint() {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(inside ? 0.14 : 0.07).cgColor
            layer?.borderColor = NSColor.white.withAlphaComponent(inside ? 0.28 : 0.13).cgColor
        }
    }
}

/// The keyboard of this Mac with what gmux does on it. Hold ⌘, ⇧, ⌥ or ⌃, or
/// click them, and the keys show what they do then.
final class Keyboard: NSView {
    private static let unit: CGFloat = 57, gap: CGFloat = 6
    private static let mods: [UInt16: NSEvent.ModifierFlags] = [55: .command, 54: .command, 56: .shift, 60: .shift, 58: .option, 61: .option, 59: .control]
    private static let rows: [[(UInt16, String, CGFloat)]] = [
        [(50, "`", 1), (18, "1", 1), (19, "2", 1), (20, "3", 1), (21, "4", 1), (23, "5", 1), (22, "6", 1), (26, "7", 1), (28, "8", 1), (25, "9", 1), (29, "0", 1), (27, "-", 1), (24, "=", 1), (51, "⌫", 1.5)],
        [(48, "⇥", 1.5), (12, "q", 1), (13, "w", 1), (14, "e", 1), (15, "r", 1), (17, "t", 1), (16, "y", 1), (32, "u", 1), (34, "i", 1), (31, "o", 1), (35, "p", 1), (33, "[", 1), (30, "]", 1), (42, "\\", 1)],
        [(57, "⇪", 1.75), (0, "a", 1), (1, "s", 1), (2, "d", 1), (3, "f", 1), (5, "g", 1), (4, "h", 1), (38, "j", 1), (40, "k", 1), (37, "l", 1), (41, ";", 1), (39, "'", 1), (36, "⏎", 1.75)],
        [(56, "⇧", 2.25), (6, "z", 1), (7, "x", 1), (8, "c", 1), (9, "v", 1), (11, "b", 1), (45, "n", 1), (46, "m", 1), (43, ",", 1), (47, ".", 1), (44, "/", 1), (60, "⇧", 2.25)],
        [(63, "fn", 1), (59, "⌃", 1), (58, "⌥", 1), (55, "⌘", 1.25), (49, "", 5), (54, "⌘", 1.25), (61, "⌥", 1), (123, "←", 1), (126, "↑", 1), (124, "→", 1)],
    ]

    private var keys: [UInt16: Key] = [:], letters: [UInt16: String] = [:]
    private let all = Shortcut.all(), line = NSTextField(labelWithString: "")
    private var held: NSEvent.ModifierFlags = []
    var onModifiers: (() -> Void)?
    /// Modifiers that were clicked; those held down count more.
    var latch: NSEvent.ModifierFlags = [] { didSet { paint() } }
    var down: UInt16? { didSet { paint() } }
    var hint: Shortcut? { didSet { paint() } }
    private(set) var said = ""
    private var now: NSEvent.ModifierFlags { held.isEmpty ? latch : held }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 14.5 * Keyboard.unit, height: 5 * Keyboard.unit + 50) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        let u = Keyboard.unit, g = Keyboard.gap
        for (y, row) in Keyboard.rows.enumerated() {
            var x: CGFloat = 0
            for (code, us, w) in row {
                letters[code] = Keyboard.named(code) ?? Keyboard.typed(code) ?? us
                let half = code == 126
                let k = Key(letters[code].flatMap { Keyboard.named(code) == nil && $0.count == 1 ? $0.uppercased() : nil } ?? us)
                k.frame = NSRect(x: x * u, y: CGFloat(y) * u, width: w * u - g, height: half ? (u - g) / 2 - 1 : u - g)
                place(k, code)
                if half {
                    // Up and down share a place.
                    letters[125] = Keyboard.named(125)
                    let d = Key("↓")
                    d.frame = NSRect(x: x * u, y: CGFloat(y) * u + (u - g) / 2 + 1, width: w * u - g, height: (u - g) / 2 - 1)
                    place(d, 125)
                }
                x += w
            }
        }
        line.font = .systemFont(ofSize: 13.5, weight: .medium)
        line.lineBreakMode = .byTruncatingTail
        line.frame = NSRect(x: 2, y: 5 * u + 12, width: 14.5 * u - 10, height: 22)
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Keyboard; the same is in the list")
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func place(_ k: Key, _ code: UInt16) {
        keys[code] = k
        addSubview(k)
        k.onHover = { [weak self] on in self?.over(code, on) }
        k.onClick = { [weak self] in
            guard let self, let m = Keyboard.mods[code] else { return }
            latch.formSymmetricDifference(m)
        }
    }

    /// Those whose menu sign is a character of its own.
    private static func named(_ code: UInt16) -> String? {
        let f: [UInt16: Int] = [123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey, 125: NSDownArrowFunctionKey, 126: NSUpArrowFunctionKey, 36: 13]
        return f[code].flatMap { UnicodeScalar($0) }.map { String($0) }
    }

    /// What the key gives with ⌘ on the layout in use, as a Czech or German one
    /// has other places for some.
    private static func typed(_ code: UInt16) -> String? {
        guard mods[code] == nil, ![51, 48, 57, 63, 49].contains(code),
              let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, n = 0, out = [UniChar](repeating: 0, count: 4)
        let ok = data.withUnsafeBytes { UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8), UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &out) }
        let s = String(utf16CodeUnits: out, count: n).lowercased()
        return ok == noErr && s.count == 1 && s.unicodeScalars.allSatisfy { $0.value > 32 && $0.value != 127 } ? s : nil
    }

    func letter(_ code: UInt16) -> String { letters[code] ?? "" }
    func find(_ key: String, _ m: NSEvent.ModifierFlags) -> Shortcut? { all.first { $0.key == key && $0.mods == m } }

    func hold(_ m: NSEvent.ModifierFlags) {
        guard m != held else { return }
        held = m
        if m.isEmpty { down = nil }
        paint()
        onModifiers?()
    }

    func tell(_ s: Shortcut?, _ m: NSEvent.ModifierFlags, _ k: String) {
        let caps = (Shortcut.signs(m) + [Shortcut.glyph(k)]).joined(separator: " ")
        say(s.map { "\(caps)   \($0.title)" } ?? (m.isEmpty ? "\(caps)   goes to the terminal" : "\(caps)   is free"), s.map { Shortcut.color($0.section) } ?? Help.soft)
    }

    private func say(_ t: String, _ color: NSColor) {
        said = t
        line.stringValue = t
        line.textColor = color
    }

    private func over(_ code: UInt16, _ on: Bool) {
        guard on, Keyboard.mods[code] == nil else { return usual() }
        let mine = all.filter { $0.key == letter(code) }
        if mine.isEmpty { return usual() }
        say(mine.map { "\($0.caps.joined(separator: "")) \($0.title)" }.joined(separator: "    "), Shortcut.color((mine.first { $0.mods == now } ?? mine[0]).section))
    }

    private func usual() { say("Hold or click ⌘ ⇧ ⌥ ⌃, point at a key, or press any shortcut to see what it does. Nothing is carried out.", Help.soft) }

    func praise() {
        guard StateView.animates else { return }
        keys.values.forEach { $0.flash() }
    }

    private func paint() {
        let m = now
        if down == nil { usual() }
        for (code, k) in keys {
            if let mine = Keyboard.mods[code] {
                k.set("", m.contains(mine) || hint?.mods.contains(mine) == true ? Help.lilac : nil, down: held.contains(mine), faint: false)
            } else if let h = hint {
                k.set("", h.key == letter(code) ? Shortcut.color(h.section) : nil, down: down == code, faint: false)
            } else if latch.isEmpty && held.isEmpty {
                k.set("", nil, down: down == code, faint: false)
            } else {
                let s = find(letter(code), m)
                k.set(s?.title ?? "", s.map { Shortcut.color($0.section) }, down: down == code, faint: s == nil)
            }
        }
    }

    private final class Key: NSView {
        private let name = NSTextField(labelWithString: ""), what = NSTextField(wrappingLabelWithString: "")
        private var state = ""
        var onHover: (Bool) -> Void = { _ in }, onClick: () -> Void = {}
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        init(_ t: String) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 9
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            layer?.masksToBounds = false
            name.stringValue = t
            name.font = Help.rounded(13, .semibold)
            name.alignment = .center
            what.font = .systemFont(ofSize: 8.5, weight: .medium)
            what.maximumNumberOfLines = 2
            what.isSelectable = false
            what.cell?.truncatesLastVisibleLine = true
            addSubview(name)
            addSubview(what)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            let small = bounds.height < 30, i = name.intrinsicContentSize, s = NSSize(width: i.width + 6, height: i.height)
            name.frame = small || what.stringValue.isEmpty ? NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height) : NSRect(x: 2, y: 3, width: s.width, height: s.height)
            what.isHidden = small
            what.frame = NSRect(x: 3, y: 22, width: bounds.width - 3, height: 24)
        }

        func set(_ t: String, _ color: NSColor?, down: Bool, faint: Bool) {
            let new = "\(t)|\(color?.description ?? "")|\(down)|\(faint)"
            guard new != state, let l = layer else { return }
            if !state.isEmpty, StateView.animates {
                let f = CATransition()
                (f.type, f.duration) = (.fade, 0.14)
                l.add(f, forKey: "change")
            }
            state = new
            // Its first words are enough on a key; the line below has them all.
            what.stringValue = t.replacingOccurrences(of: "…", with: "")
            what.textColor = .white
            name.textColor = color == nil && faint ? NSColor.white.withAlphaComponent(0.38) : .white
            l.backgroundColor = (color?.withAlphaComponent(down ? 0.85 : 0.34) ?? NSColor.white.withAlphaComponent(down ? 0.35 : faint ? 0.05 : 0.09)).cgColor
            l.borderColor = (color?.withAlphaComponent(0.75) ?? NSColor.white.withAlphaComponent(faint ? 0.09 : 0.16)).cgColor
            (l.shadowColor, l.shadowOffset, l.shadowRadius, l.shadowOpacity) = ((color ?? .black).cgColor, .zero, down ? 12 : 7, color == nil ? 0 : down ? 0.9 : 0.35)
            l.setAffineTransform(down ? CGAffineTransform(translationX: 0, y: 1.5) : .identity)
            needsLayout = true
        }

        func flash() {
            let a = CABasicAnimation(keyPath: "backgroundColor")
            (a.fromValue, a.duration) = (NSColor(srgbRed: 0.35, green: 0.9, blue: 0.6, alpha: 0.6).cgColor, 0.45)
            layer?.add(a, forKey: "flash")
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self))
        }
        override func mouseEntered(with _: NSEvent) { onHover(true) }
        override func mouseExited(with _: NSEvent) { onHover(false) }
        override func mouseDown(with _: NSEvent) { onClick() }
    }
}

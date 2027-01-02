import AppKit

/// The right side: the sessions of one tab, next to each other if it is split.
final class Stage: NSView {
    /// Terminals kept ready for an instant switch; the rest reattach when chosen.
    private let keep = 6
    private(set) var panes: [Pane] = []         // most recently shown first
    private(set) var tab: Item?
    private(set) var focused: Int?
    private var lines: [Line] = []
    private var turn = 0
    var tint = NSColor.controlAccentColor { didSet { mark() } }
    var onFocus: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onRatio: (Int, Double) -> Void = { _, _ in }
    var onEven: () -> Void = {}
    var onDrop: (Cargo, Int, Side) -> Void = { _, _, _ in }
    enum Side { case left, right, top, bottom, middle }
    /// Where a drop would go.
    private let target = NSView()
    let search = SearchBar(), veil = Veil()
    var isLocked: (Item?) -> Bool = { _ in false }
    private(set) var locked = false
    /// Something else is in front of the terminals: no key may reach them.
    var away = false
    func refocus() { if locked { window?.makeFirstResponder(veil) } else { window?.makeFirstResponder(current?.term) } }
    /// The part in use alone, the others behind it.
    var zoomed = false {
        didSet {
            if !(tab?.isSplit ?? false) { zoomed = false }
            if zoomed != oldValue {
                place()
                mark()
            }
        }
    }
    var paneMenu: (Int) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.gmux, .fileURL])
        target.wantsLayer = true
        target.layer?.cornerRadius = 8
        target.layer?.borderWidth = 2
        target.isHidden = true
        addSubview(target)
        addSubview(search)
        addSubview(veil)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    // MARK: dropping

    static func side(_ p: NSPoint, _ f: NSRect) -> Side {
        let x = (p.x - f.minX) / f.width, y = (p.y - f.minY) / f.height
        if abs(x - 0.5) < 0.18, abs(y - 0.5) < 0.18 { return .middle }
        let edges: [(CGFloat, Side)] = [(x, .left), (1 - x, .right), (y, .top), (1 - y, .bottom)]
        return edges.min { $0.0 < $1.0 }!.1
    }

    private func goal(_ i: NSDraggingInfo) -> (Cargo, Pane, Side)? {
        let at = convert(i.draggingLocation, from: nil)
        guard !locked, let cargo = Cargo.read(i), let p = visible.first(where: { !$0.isHidden && $0.frame.contains(at) }) else { return nil }
        switch cargo {
        case let .session(s) where s == p.session: return nil
        case let .item(t) where t == tab?.id: return nil
        default: return (cargo, p, Stage.side(at, p.frame))
        }
    }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }

    /// Files from elsewhere: their paths are written where they are dropped.
    private func files(_ i: NSDraggingInfo) -> (String, Pane)? {
        let at = convert(i.draggingLocation, from: nil)
        guard !locked, let t = Ghostty.paths(i.draggingPasteboard), let p = visible.first(where: { !$0.isHidden && $0.frame.contains(at) }) else { return nil }
        return (t, p)
    }

    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation {
        if files(i) != nil { return .copy }
        guard let (_, p, side) = goal(i) else {
            target.isHidden = true
            return []
        }
        var r = p.frame.insetBy(dx: 4, dy: 4)
        switch side {
        case .left: r.size.width /= 2
        case .right: r.origin.x += r.width / 2; r.size.width /= 2
        case .top: r.size.height /= 2
        case .bottom: r.origin.y += r.height / 2; r.size.height /= 2
        case .middle: r = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.2)
        }
        target.layer?.backgroundColor = tint.withAlphaComponent(0.35).cgColor
        target.layer?.borderColor = tint.cgColor
        if target.isHidden {
            target.frame = r
            target.isHidden = false
            addSubview(target)
        } else if target.frame != r {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = StateView.animates ? 0.12 : 0
                target.animator().frame = r
            }
        }
        return .move
    }

    override func draggingExited(_: NSDraggingInfo?) { target.isHidden = true }
    override func draggingEnded(_: NSDraggingInfo) { target.isHidden = true }

    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        target.isHidden = true
        if let (t, p) = files(i) {
            p.term.write(t)
            focus(p.session)
            return true
        }
        guard let (cargo, p, side) = goal(i) else { return false }
        onDrop(cargo, p.session, side)
        return true
    }

    // MARK: sizes by keyboard

    /// Moves the closest divider in that direction.
    func grow(_ dx: Int, _ dy: Int) {
        guard let f = focused, let (n, _) = tab?.root?.around(f).last(where: { $0.0.down == (dy != 0) }) else { return NSSound.beep() }
        onRatio(n.id, min(max(n.ratio + 0.05 * Double(dx + dy), 0.08), 0.92))
    }

    func take(_ percent: Int) {
        guard let f = focused, let (n, first) = tab?.root?.around(f).last else { return NSSound.beep() }
        onRatio(n.id, first ? Double(percent) / 100 : 1 - Double(percent) / 100)
    }

    /// The session that is in the small window, if one is.
    var elsewhere: () -> [Int] = { [] }
    /// A terminal went by itself.
    var onLost: () -> Void = {}
    func pane(_ session: Int?) -> Pane? { panes.first { $0.session == session } }
    var current: Pane? { pane(focused) }
    var visible: [Pane] { panes.filter { p in tab?.sessions.contains(p.session) ?? false } }

    func show(_ item: Item?, focus: Int?) {
        let ids = item?.sessions ?? []
        let moved = item?.id != tab?.id
        locked = isLocked(item)
        if moved || locked { search.close() }
        tab = item
        // First of all, and off again only once something else is in view.
        if locked, let item { veil.cover(item.id, tint: tint) }
        panes.forEach { $0.term.locked = locked && ids.contains($0.session) }
        focused = focus ?? ids.first
        if moved || ids.count < 2 { zoomed = false }
        turn += 1
        let now = turn
        let before = panes.filter { !$0.isHidden && $0.alphaValue == 1 }
        window?.layoutIfNeeded()
        for id in ids where pane(id) == nil && !elsewhere().contains(id) {
            var size = bounds.size
            item?.root?.rects(bounds, gap: 1, { if $0 == id { size = $1.size } })
            let p = Pane(id, scale: window?.backingScaleFactor ?? 2, size: size)
            p.alphaValue = 0
            p.term.locked = locked
            p.term.onClose = { [weak self, weak p] in
                // The connector ended: the session did, or another window took it.
                if let self, let p {
                    self.drop(p)
                    self.onLost()
                }
            }
            p.term.onFocus = { [weak self] in
                guard let self, self.focused != id, self.tab?.sessions.contains(id) ?? false else { return }
                self.focused = id
                if self.zoomed { self.place() }
                self.mark()
                self.onFocus(id)
            }
            p.onBar = { [weak self] b in
                b.onClose = { self?.onClose(id) }
                b.onPress = { self?.focus(id) }
                b.onMenu = { self?.paneMenu(id) }
            }
            panes.append(p)
            addSubview(p)
        }
        panes = panes.filter { ids.contains($0.session) } + panes.filter { !ids.contains($0.session) }
        for p in visible {
            p.split = ids.count > 1
            p.isHidden = false
            p.term.setVisible(onScreen)
        }
        place()
        let late = visible.filter { !$0.term.shown }
        let reveal = { [weak self] in
            guard let self, self.turn == now else { return }
            if !self.locked { self.veil.uncover() }
            for p in self.panes {
                let on = self.tab?.sessions.contains(p.session) ?? false
                if on {
                    p.alphaValue = 1
                } else {
                    if !p.isHidden || p.left == 0 { p.left = CACurrentMediaTime() }
                    p.isHidden = true
                    p.term.setVisible(false)
                }
            }
            self.tidy()
        }
        if late.isEmpty || before.isEmpty || before.contains(where: { ids.contains($0.session) }) {
            reveal()
        } else {
            // The old picture stays until the new one is there, all of it: one
            // see-through terminal over another is neither.
            visible.forEach { $0.alphaValue = 0 }
            late.forEach { $0.term.onReady = { if late.allSatisfy(\.term.shown) { reveal() } } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: reveal)
        }
        while panes.count > max(keep, ids.count) { drop(panes.last!) }
        if away {} else if locked { window?.makeFirstResponder(veil) } else if moved || window?.firstResponder as? TerminalView !== current?.term { window?.makeFirstResponder(current?.term) }
        mark()
    }

    /// Each kept one costs about 35 MB and follows its session unseen. After a
    /// few minutes only the one used before stays; the others take a moment.
    private var tidying = false
    private func tidy() {
        let now = CACurrentMediaTime(), spare = panes.filter(\.isHidden).filter { !(tab?.sessions.contains($0.session) ?? false) }.dropFirst()
        for p in spare where now - p.left > Stage.patience { drop(p) }
        guard !tidying, spare.contains(where: { now - $0.left <= Stage.patience }) else { return }
        tidying = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Stage.patience / 3 + 0.1) { [weak self] in
            self?.tidying = false
            self?.tidy()
        }
    }
    static let patience = Double(ProcessInfo.processInfo.environment["GMUX_PATIENCE"] ?? "") ?? 180

    /// Nothing is drawn for a window nobody can see. Test windows lie behind others.
    var onScreen: Bool { Controller.test != nil || window?.occlusionState.contains(.visible) ?? true }

    func find(_ text: String? = nil) {
        guard !locked, let t = current?.term else { return }
        search.open(t, text)
        place()
    }

    func recolour() {
        lines.forEach { $0.needsDisplay = true }
        for p in panes {
            p.recolour()
            if p.split { p.bar.set(focused: p.session == focused, tint: tint, zoomed: zoomed) }
        }
    }

    func focus(_ session: Int) { if !locked, !away, let p = pane(session) { window?.makeFirstResponder(p.term) } }

    func drop(_ p: Pane) {
        if search.term === p.term { search.close() }
        p.removeFromSuperview()
        p.term.dispose()
        panes.removeAll { $0 === p }
    }

    func clear() {
        panes.forEach(drop)
        tab = nil
        focused = nil
        locked = false
        veil.uncover()
        place()
    }

    /// The nearest pane in a direction, seen from the one in use.
    func neighbour(_ dx: CGFloat, _ dy: CGFloat) -> Int? {
        var all: [(session: Int, frame: NSRect)] = []
        tab?.root?.rects(bounds, gap: 1, { all.append(($0, $1)) })
        guard let from = all.first(where: { $0.session == focused })?.frame else { return nil }
        return all.filter { p in
            let f = p.frame
            return dx > 0 ? f.minX >= from.maxX : dx < 0 ? f.maxX <= from.minX : dy > 0 ? f.minY >= from.maxY : f.maxY <= from.minY
        }.min { a, b in
            func far(_ f: NSRect) -> CGFloat { hypot(f.midX - from.midX, f.midY - from.midY) }
            return far(a.frame) < far(b.frame)
        }?.session
    }

    private func mark() {
        for p in visible {
            if p.split { p.bar.set(focused: p.session == focused, tint: tint, zoomed: zoomed) }
            // A new surface believes it has the keyboard until told.
            p.term.windowFocus(window?.isKeyWindow ?? false)
        }
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        place()
    }

    private func place() {
        var n = 0
        for p in visible { p.isHidden = zoomed && p.session != focused }
        tab?.root?.rects(bounds, gap: 1, { if let p = self.pane($0) { p.frame = self.zoomed && $0 == self.focused ? self.bounds : $1 } }, { node, r, whole in
            if self.zoomed { return }
            if n == self.lines.count {
                self.lines.append(Line())
                self.addSubview(self.lines[n])
            }
            let l = self.lines[n]
            n += 1
            // Easier to grab than it looks.
            l.frame = node.down ? r.insetBy(dx: 0, dy: -3) : r.insetBy(dx: -3, dy: 0)
            l.down = node.down
            l.onDrag = { [weak self] p in
                guard let self else { return }
                let at = self.convert(p, from: nil)
                let v = min(max(node.down ? (at.y - whole.minY) / whole.height : (at.x - whole.minX) / whole.width, 0.08), 0.92)
                self.tab?.root?.set(node.id, ratio: v)
                self.place()
                self.dragged = (node.id, v)
            }
            l.onDone = { [weak self] in
                if let d = self?.dragged { self?.onRatio(d.0, d.1) }
                self?.dragged = nil
            }
            l.onTwice = { [weak self] in self?.onEven() }
        })
        while lines.count > n { lines.removeLast().removeFromSuperview() }
        for l in lines { addSubview(l) }        // above the terminals
        if !search.isHidden {
            addSubview(search)
            let f = search.term.flatMap { t in visible.first { $0.term === t } }?.frame ?? bounds
            search.frame = NSRect(x: max(f.maxX - 312, f.minX + 4), y: f.minY + ((tab?.isSplit ?? false) ? 32 : 8), width: min(300, f.width - 8), height: 36)
        }
        if !veil.isHidden {
            addSubview(veil)
            veil.frame = bounds
        }
    }

    private var dragged: (Int, Double)?
}

final class Line: NSView {
    var down = false { didSet { if down != oldValue { window?.invalidateCursorRects(for: self) } } }
    var onDrag: (NSPoint) -> Void = { _ in }
    var onDone: () -> Void = {}
    var onTwice: () -> Void = {}

    override func draw(_: NSRect) {
        let r = down ? NSRect(x: 0, y: 3, width: bounds.width, height: 1) : NSRect(x: 3, y: 0, width: 1, height: bounds.height)
        // No terminal is behind it, only what is behind the window.
        for c in [Ghostty.shared.background, .white.withAlphaComponent(0.16)] {
            c.setFill()
            r.fill(using: .sourceOver)
        }
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: down ? .resizeUpDown : .resizeLeftRight) }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 { onTwice() } }
    override func mouseDragged(with e: NSEvent) { onDrag(e.locationInWindow) }
    override func mouseUp(with _: NSEvent) { onDone() }
}

/// One terminal; in a split with a bar that says what it is.
final class Pane: NSView {
    let session: Int
    let term: TerminalView
    /// Made when it is first in a split; most never are.
    private(set) lazy var bar: PaneBar = {
        let b = PaneBar()
        addSubview(b)
        onBar(b)
        return b
    }()
    var onBar: (PaneBar) -> Void = { _ in }
    private var made = false
    /// In place of a terminal that has no picture yet: otherwise one looks
    /// through a hole in the window.
    private var fill: NSView? = NSView()
    /// When it was last in view.
    var left = 0.0
    var split = false { didSet { if split != oldValue { place() } } }

    init(_ session: Int, scale: CGFloat, size: NSSize) {
        self.session = session
        term = TerminalView(session: session, scale: scale, size: size)
        super.init(frame: NSRect(origin: .zero, size: size))
        fill?.wantsLayer = true
        recolour()
        fill.map(addSubview)
        addSubview(term)
        term.alphaValue = 0
        term.onShown = { [weak self] in
            self?.term.alphaValue = 1
            self?.fill?.removeFromSuperview()
            self?.fill = nil
        }
        // One that never says it is ready may have something to say.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak term] in term?.shown = true }
        place()
    }

    func recolour() { fill?.layer?.backgroundColor = Ghostty.shared.background.cgColor }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        place()
    }

    private func place() {
        let h: CGFloat = split ? 26 : 0
        if split || made { bar.isHidden = !split; bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: 26); made = true }
        term.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(bounds.height - h, 1))
        fill?.frame = term.frame
    }
}

final class PaneBar: NSView, NSDraggingSource {
    private let icon = NSImageView(), state = StateView(), name = NSTextField(labelWithString: ""), close = NSButton()
    var onClose: () -> Void = {}
    var onPress: () -> Void = {}
    var onMenu: () -> Void = {}

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        let bg = Ghostty.shared.dark
        layer?.backgroundColor = bg.cgColor
        name.font = .systemFont(ofSize: 11, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "End session")
        close.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        close.isBordered = false
        close.refusesFirstResponder = true
        close.contentTintColor = .secondaryLabelColor
        close.toolTip = "End session"
        close.target = self
        close.action = #selector(end)
        for v in [icon, name, state, close] as [NSView] { addSubview(v) }
        toolTip = "Drag to move this part"
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        icon.frame = NSRect(x: 9, y: 5, width: 16, height: 16)
        name.frame = NSRect(x: 30, y: 5, width: max(s.width - 82, 0), height: 15)
        state.frame = NSRect(x: s.width - 47, y: 5, width: 16, height: 16)
        close.frame = NSRect(x: s.width - 25, y: 4, width: 18, height: 18)
    }

    private var session = 0

    func set(_ s: Session, _ look: StateView.Look, _ l: Layout) {
        session = s.id
        state.set(look)
        icon.image = s.kind.badge(16)
        let t = s.detail + (l.on("context") ? s.context.map { "  ·  \($0)%" } ?? "" : "") + (s.git.isEmpty ? "" : "  ·  " + s.git)
        if said != [s.name, t] { said = [s.name, t]; write() }
    }

    func set(focused: Bool, tint: NSColor, zoomed: Bool) {
        close.toolTip = zoomed ? "End session (the split is behind this part, ⇧⌘⏎)" : "End session"
        layer?.backgroundColor = focused ? tint.withAlphaComponent(0.26).cgColor : Ghostty.shared.dark.cgColor
        if self.focused != focused { self.focused = focused; write() }
        icon.alphaValue = focused ? 1 : 0.55
    }

    private var said: [String] = [], focused = false
    private func write() {
        guard said.count == 2 else { return }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let t = NSMutableAttributedString(string: said[0], attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: focused ? NSColor.labelColor : .secondaryLabelColor, .paragraphStyle: p])
        t.append(NSAttributedString(string: "   " + said[1], attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: focused ? NSColor.secondaryLabelColor : .tertiaryLabelColor, .paragraphStyle: p]))
        name.attributedStringValue = t
    }

    @objc private func end() { onClose() }
    override func mouseDown(with _: NSEvent) { onPress() }
    override func menu(for _: NSEvent) -> NSMenu? {
        onMenu()
        return nil
    }

    override func mouseDragged(with e: NSEvent) {
        let p = NSPasteboardItem()
        p.setString(Cargo.session(session).text, forType: .gmux)
        let d = NSDraggingItem(pasteboardWriter: p), w = min(bounds.width, 260)
        let at = convert(e.locationInWindow, from: nil)
        let shot = bitmapImageRepForCachingDisplay(in: bounds)
        shot.map { cacheDisplay(in: bounds, to: $0) }
        let image = NSImage(size: NSSize(width: w, height: bounds.height), flipped: false) { r in
            NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).addClip()
            shot?.draw(at: .zero)
            return true
        }
        d.setDraggingFrame(NSRect(x: at.x - min(at.x, w / 2), y: 0, width: w, height: bounds.height), contents: image)
        beginDraggingSession(with: [d], event: e, source: self)
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .withinApplication ? .move : [] }
}

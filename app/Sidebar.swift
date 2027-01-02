import AppKit

extension NSPasteboard.PasteboardType {
    static let gmux = NSPasteboard.PasteboardType("cloud.souris.gmux.item")
}

/// What is dragged: a tab or group, or one session out of a split.
enum Cargo {
    case item(Int), session(Int)

    var text: String { switch self { case let .item(i): "item:\(i)"; case let .session(s): "session:\(s)" } }

    static func read(_ i: NSDraggingInfo) -> Cargo? {
        let p = i.draggingPasteboard.string(forType: .gmux)?.split(separator: ":") ?? []
        guard p.count == 2, let n = Int(p[1]) else { return nil }
        return p[0] == "item" ? .item(n) : .session(n)
    }
}

/// One line of the sidebar.
struct SideRow: Equatable {
    enum Kind { case group, tab, split, pane }
    enum Part { case whole, top, middle, bottom }

    let kind: Kind
    let item: Item
    var session: Int?
    var group: Item?
    var part = Part.whole
    var key: String { kind == .pane ? "p\(session!)" : "i\(item.id)" }

    /// A closed group still shows the tab that is in view, until another one is.
    static func all(_ s: Space?, open: Int? = nil) -> [SideRow] {
        func rows(_ t: Item, _ g: Item?) -> [SideRow] {
            let ids = t.sessions
            guard ids.count > 1 else { return [SideRow(kind: .tab, item: t, session: ids.first, group: g)] }
            return [SideRow(kind: .split, item: t, group: g, part: .top)] + ids.map { SideRow(kind: .pane, item: t, session: $0, group: g, part: $0 == ids.last ? .bottom : .middle) }
        }
        return (s?.items ?? []).flatMap { i in i.group ? [SideRow(kind: .group, item: i)] + i.tabs.filter { !i.collapsed || $0.id == open }.flatMap { rows($0, i) } : rows(i, nil) }
    }
}

/// Above the spaces, as it shows all of them.
final class AllButton: NSView {
    private let icon = NSImageView(image: NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: nil) ?? NSImage()), text = NSTextField(labelWithString: "Overview"), keys = NSTextField(labelWithString: "⇧⌘O")
    private let press: () -> Void
    private var inside = false
    private(set) var on = false
    private var tint = NSColor.controlAccentColor

    init(_ press: @escaping () -> Void) {
        self.press = press
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        text.font = .systemFont(ofSize: 12, weight: .semibold)
        keys.font = .systemFont(ofSize: 10)
        keys.textColor = .secondaryLabelColor
        for v in [icon, text, keys] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 16), text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 33),
            keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10), text.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -6),
        ])
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        toolTip = "All sessions of all spaces"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Overview")
        paint()
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ on: Bool, _ tint: NSColor) {
        (self.on, self.tint) = (on, tint)
        setAccessibilityValue(on ? "selected" : "")
        paint()
    }

    private func paint() {
        layer?.backgroundColor = (on ? tint.withAlphaComponent(0.42) : .white.withAlphaComponent(inside ? 0.14 : 0.07)).cgColor
        icon.contentTintColor = on ? .white : tint
    }

    override func hitTest(_ p: NSPoint) -> NSView? { super.hitTest(p) == nil ? nil : self }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseEntered(with _: NSEvent) { inside = true; paint() }
    override func mouseExited(with _: NSEvent) { inside = false; paint() }
    override func mouseDown(with _: NSEvent) { press() }
    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

final class Sidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private unowned let c: Controller
    private var rows: [SideRow] = []
    private var space: Int?
    private let table = List(), scroll = Swipe(), wash = CAGradientLayer()
    private let icon = NSButton(), name = NSTextField(labelWithString: ""), plus = NSButton()
    private(set) lazy var all = AllButton { [weak c] in c?.toggleOverview() }
    let spaces: SpaceBar
    private let elsewhere = Elsewhere(), notice = Notice()
    private lazy var fresh = Notice(.systemGreen, onClick: { [weak self] in self?.c.about(); self?.offer(nil) }, onClose: { [weak self] in self?.offer(nil) })
    func offer(_ text: String?) { fresh.set(text.map { [$0] } ?? []) }

    init(_ c: Controller) {
        self.c = c
        spaces = SpaceBar(c)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(wash)

        table.addTableColumn(NSTableColumn(identifier: .init("s")))
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(renamed)
        table.registerForDraggedTypes([.gmux])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.onMenu = { [weak self] in self?.menu($0) }
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.onSwipe = { [weak c] in if c?.world.layout.on("swipe") ?? false { c?.stepSpace($0) } }
        elsewhere.onPress = { [weak c] in c?.answerElsewhere() }

        name.font = .systemFont(ofSize: 13, weight: .bold)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New session")
        plus.toolTip = "New session  ⌘T"
        plus.action = #selector(new)
        icon.toolTip = "Space settings"
        icon.action = #selector(settings)
        for b in [icon, plus] {
            b.isBordered = false
            b.refusesFirstResponder = true
            b.target = self
            b.contentTintColor = .secondaryLabelColor
        }
        for v in [all, icon, name, plus, scroll, fresh, notice, elsewhere, spaces] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let twice = NSClickGestureRecognizer(target: self, action: #selector(renameSpace))
        twice.numberOfClicksRequired = 2
        name.addGestureRecognizer(twice)
        let top = safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), icon.topAnchor.constraint(equalTo: all.bottomAnchor, constant: 10),
            all.topAnchor.constraint(equalTo: top, constant: 4), all.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), all.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), all.heightAnchor.constraint(equalToConstant: 30),
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7), name.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: plus.leadingAnchor, constant: -6),
            plus.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), plus.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            plus.widthAnchor.constraint(equalToConstant: 22), plus.heightAnchor.constraint(equalToConstant: 22),
            scroll.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8), scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: fresh.topAnchor),
            fresh.leadingAnchor.constraint(equalTo: elsewhere.leadingAnchor), fresh.trailingAnchor.constraint(equalTo: elsewhere.trailingAnchor), fresh.bottomAnchor.constraint(equalTo: notice.topAnchor, constant: -4),
            notice.leadingAnchor.constraint(equalTo: elsewhere.leadingAnchor), notice.trailingAnchor.constraint(equalTo: elsewhere.trailingAnchor), notice.bottomAnchor.constraint(equalTo: elsewhere.topAnchor, constant: -4),
            elsewhere.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), elsewhere.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            elsewhere.bottomAnchor.constraint(equalTo: spaces.topAnchor),
            spaces.leadingAnchor.constraint(equalTo: leadingAnchor), spaces.trailingAnchor.constraint(equalTo: trailingAnchor),
            spaces.bottomAnchor.constraint(equalTo: bottomAnchor), spaces.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds
        CATransaction.commit()
        table.tableColumns[0].width = scroll.contentSize.width
    }

    func update(by step: Int = 0) {
        all.set(c.overview.isOpen, c.tint)
        guard let s = c.current else { return }
        let new = SideRow.all(s, open: c.tab?.id)
        if name.stringValue != s.name { name.stringValue = s.name }
        icon.image = Icon.image(s.icon, 16, c.tint)
        // The space's colour washes over the glass.
        wash.isHidden = !c.world.layout.on("wash")
        notice.set(c.world.problems ?? [])
        elsewhere.set(c.world.layout.on("elsewhere") ? c.waiting(here: false).compactMap { s in c.world.layout.space(of: c.world.layout.tab(with: s.id)?.id).map { (s, $0) } } : [])
        wash.colors = [c.tint.withAlphaComponent(0.34).cgColor, c.tint.withAlphaComponent(0.10).cgColor]
        if s.id != space {
            space = s.id
            rows = new
            table.reloadData()
            if step != 0, StateView.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let t = CATransition()
                t.type = .push
                t.subtype = step > 0 ? .fromRight : .fromLeft
                t.duration = 0.22
                t.timingFunction = CAMediaTimingFunction(name: .easeOut)
                scroll.contentView.wantsLayer = true
                scroll.contentView.layer?.add(t, forKey: "space")
            }
        } else if new.map(\.key) != rows.map(\.key) {
            let diff = new.map(\.key).difference(from: rows.map(\.key))
            rows = new
            table.beginUpdates()
            for d in diff.removals.reversed() { if case let .remove(i, _, _) = d { table.removeRows(at: [i], withAnimation: .effectFade) } }
            for d in diff.insertions { if case let .insert(i, _, _) = d { table.insertRows(at: [i], withAnimation: .effectFade) } }
            table.endUpdates()
            table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices))
        } else {
            let was = rows
            rows = new
            let other = IndexSet(new.indices.filter { was[$0].kind != new[$0].kind })
            if !other.isEmpty { table.noteHeightOfRows(withIndexesChanged: other) }
        }
        for i in rows.indices {
            if let v = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? SideCell { v.fill(rows[i], c) }
            if let v = table.rowView(atRow: i, makeIfNecessary: false) as? SideRowView { style(v, rows[i]) }
        }
        spaces.update()
    }

    func reveal() { if let i = rows.firstIndex(where: { $0.item.id == c.tab?.id }) { table.scrollRowToVisible(i) } }

    private func style(_ v: SideRowView, _ r: SideRow) {
        let active = r.kind != .group && r.item.id == c.tab?.id && !c.overview.isOpen
        let own = Tint.color(r.item.color)
        v.set(part: r.part, inset: r.group == nil ? 8 : 20,
              fill: r.kind == .group ? nil : active ? (own ?? c.tint).withAlphaComponent(0.42) : own?.withAlphaComponent(0.16) ?? (r.part == .whole ? nil : .white.withAlphaComponent(0.06)),
              line: r.group.map { Tint.color($0.color) ?? .white.withAlphaComponent(0.25) })
    }

    @objc private func new() { c.newSession() }
    @objc private func settings() { if let s = c.current { c.menuSpace(s, below: icon) } }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        let r = rows[table.clickedRow]
        switch r.kind {
        case .group: Service.edit("set", ["id": r.item.id, "collapsed": !r.item.collapsed])
        case .tab, .split: c.select(tab: r.item.id)
        case .pane: c.select(session: r.session!)
        }
    }

    @objc private func renameSpace() { c.style.open(.space) }
    @objc private func renamed() {
        guard rows.indices.contains(table.clickedRow) else { return }
        let r = rows[table.clickedRow]
        if r.kind == .group {
            // The first click of the two folded or unfolded it: undo that.
            Service.edit("set", ["id": r.item.id, "collapsed": !r.item.collapsed])
        }
        switch r.kind {
        case .group: c.style.open(.group, item: r.item)
        case .tab, .pane: c.style.open(.session, part: r.session)
        default: c.style.open(.split, item: r.item)
        }
    }

    private func menu(_ i: Int) {
        guard rows.indices.contains(i) else { return c.current.map { c.menuSpace($0) } ?? () }
        let r = rows[i]
        switch r.kind {
        case .group: c.menuGroup(r.item)
        case .split: c.menuTab(r.item)
        case .tab, .pane: if let s = r.session { c.menuSession(s, tab: r.item) }
        }
    }

    /// A right click on that tab, for the self-test.
    func poke(_ item: Int) {
        let r = table.rect(ofRow: line(item)), p = table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: p, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { table.rightMouseDown(with: e) }
    }

    func numberOfRows(in _: NSTableView) -> Int { rows.count }
    func tableView(_: NSTableView, heightOfRow r: Int) -> CGFloat { rows[r].kind == .tab ? 42 : rows[r].kind == .pane ? 27 : 30 }

    func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? {
        let v = t.makeView(withIdentifier: .init("row"), owner: nil) as? SideRowView ?? SideRowView()
        style(v, rows[r])
        return v
    }

    func tableView(_ t: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let v = t.makeView(withIdentifier: .init("cell"), owner: nil) as? SideCell ?? SideCell()
        v.fill(rows[row], c)
        return v
    }

    // MARK: dragging

    func tableView(_: NSTableView, pasteboardWriterForRow r: Int) -> NSPasteboardWriting? {
        let p = NSPasteboardItem()
        p.setString((rows[r].kind == .pane ? Cargo.session(rows[r].session!) : .item(rows[r].item.id)).text, forType: .gmux)
        return p
    }

    private enum Goal { case beside(Int), into(Int), at(Int?, Int) }

    /// On a tab: split it. On a group: into it. Between two: there.
    private func goal(_ cargo: Cargo, _ row: Int, _ on: Bool) -> Goal? {
        guard let s = c.current else { return nil }
        let isGroup = if case let .item(i) = cargo { c.world.layout.item(i)?.group ?? false } else { false }
        let end = Goal.at(nil, s.items.count)
        guard rows.indices.contains(row) else { return end }
        let r = rows[row]
        if on {
            if isGroup { return nil }
            if r.kind == .group { return .into(r.item.id) }
            switch cargo {
            case let .item(i): return i == r.item.id ? nil : .beside(r.session ?? r.item.sessions[0])
            case let .session(x): return x == r.session ? nil : r.kind == .split ? nil : .beside(r.session!)
            }
        }
        if r.kind == .pane { return nil }
        if let g = r.group {
            if isGroup { return .at(nil, s.items.firstIndex { $0.id == g.id } ?? 0) }
            return .at(g.id, g.tabs.firstIndex { $0.id == r.item.id } ?? 0)
        }
        return .at(nil, s.items.firstIndex { $0.id == r.item.id } ?? s.items.count)
    }

    func tableView(_: NSTableView, validateDrop i: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard let cargo = Cargo.read(i) else { return [] }
        return goal(cargo, row, op == .on) == nil ? [] : .move
    }

    func tableView(_: NSTableView, acceptDrop i: NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        Cargo.read(i).map { drop($0, row, op == .on) } ?? false
    }

    func line(_ item: Int) -> Int { rows.firstIndex { $0.item.id == item } ?? -1 }     // for the self-test

    @discardableResult
    func drop(_ cargo: Cargo, _ row: Int, _ on: Bool) -> Bool {
        guard let g = goal(cargo, row, on), let s = c.current else { return false }
        func move(_ id: Int, _ group: Int?, _ at: Int?) {
            // Positions count without the thing that moves.
            let list = group.flatMap { g in s.items.first { $0.id == g }?.tabs } ?? s.items
            let from = list.firstIndex { $0.id == id }
            Service.edit("move", ["id": id, "space": s.id, "group": group, "at": at.map { a in from.map { $0 < a ? a - 1 : a } ?? a }])
        }
        switch (cargo, g) {
        case let (.item(id), .beside(w)): Service.edit("join_tab", ["id": id, "with": w, "down": false])
        case let (.session(x), .beside(w)): Service.edit("join", ["session": x, "with": w, "down": false])
        case let (.item(id), .into(g)): move(id, g, nil)
        case let (.item(id), .at(g, n)): move(id, g, n)
        case let (.session(x), .into(g)): c.takeOut(x) { move($0, g, nil) }
        case let (.session(x), .at(g, n)): c.takeOut(x) { move($0, g, n) }
        }
        return true
    }
}

/// Asks for the row that is under the pointer, or none.
private final class List: NSTableView {
    var onMenu: (Int) -> Void = { _ in }
    override func menu(for e: NSEvent) -> NSMenu? {
        onMenu(row(at: convert(e.locationInWindow, from: nil)))
        return nil
    }
    // With ctrl held it was for the menu.
    override func mouseDown(with e: NSEvent) { if !e.modifierFlags.contains(.control) { super.mouseDown(with: e) } }
}

/// Two fingers sideways go to the next space.
private final class Swipe: NSScrollView {
    var onSwipe: (Int) -> Void = { _ in }
    private var sum: CGFloat = 0, sideways: Bool?

    override func scrollWheel(with e: NSEvent) {
        if e.phase == .began { (sum, sideways) = (0, nil) }
        if e.phase == .changed || e.phase == .began {
            if sideways == nil, abs(e.scrollingDeltaX) + abs(e.scrollingDeltaY) > 0 { sideways = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) }
            if sideways == true {
                let before = abs(sum)
                sum += e.scrollingDeltaX
                if before < 60, abs(sum) >= 60 { onSwipe(sum < 0 ? 1 : -1) }
            }
        }
        if sideways != true { super.scrollWheel(with: e) }
    }
}

/// Draws a tab as a card; the rows of a split share one.
final class SideRowView: NSTableRowView {
    private var part = SideRow.Part.whole, inset: CGFloat = 8, fill: NSColor?, line: NSColor?, hover = false

    init() {
        super.init(frame: .zero)
        identifier = .init("row")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(part: SideRow.Part, inset: CGFloat, fill: NSColor?, line: NSColor?) {
        guard (self.part, self.inset, self.fill, self.line) != (part, inset, fill, line) else { return }
        (self.part, self.inset, self.fill, self.line) = (part, inset, fill, line)
        needsDisplay = true
    }

    private func hover(_ on: Bool) {
        hover = on
        needsDisplay = true
        if numberOfColumns > 0 { (view(atColumn: 0) as? SideCell)?.hover = on }
    }
    override func mouseEntered(with _: NSEvent) { hover(true) }
    override func mouseExited(with _: NSEvent) { hover(false) }
    override func prepareForReuse() {
        super.prepareForReuse()
        hover = false
    }

    override func drawBackground(in _: NSRect) {
        if let line {
            line.setFill()
            NSRect(x: 13, y: 0, width: 2, height: bounds.height).fill()
        }
        guard let c = fill ?? (hover ? .white.withAlphaComponent(0.07) : nil) else { return }
        var r = NSRect(x: inset, y: 1, width: bounds.width - inset - 8, height: bounds.height - 2)
        // Past the edge where the card goes on, so its corners are cut off there.
        if part == .top || part == .middle { r.size.height += 20 }
        if part == .bottom || part == .middle { r.origin.y -= 20; r.size.height += 20 }
        c.setFill()
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func drawDraggingDestinationFeedback(in _: NSRect) {
        NSColor.white.withAlphaComponent(0.8).setStroke()
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 7, dy: 2), xRadius: 9, yRadius: 9)
        p.lineWidth = 1.5
        p.stroke()
    }
}

final class SideCell: NSTableCellView {
    private let icon = NSImageView(), name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: ""), dot = StateView(), close = NSButton()
    private let full = CALayer(), track = CALayer()
    private var row: SideRow?
    private weak var c: Controller?
    var hover = false { didSet { close.isHidden = !hover; dot.isHidden = hover } }
    private var context: Int?

    init() {
        super.init(frame: .zero)
        identifier = .init("cell")
        for l in [name, detail] { l.lineBreakMode = .byTruncatingTail }
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        wantsLayer = true
        for l in [track, full] {
            l.cornerRadius = 1
            layer?.addSublayer(l)
        }
        track.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "End")
        close.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        close.isBordered = false
        close.isHidden = true
        close.refusesFirstResponder = true
        close.target = self
        close.action = #selector(end)
        for v in [icon, name, detail, dot, close] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func prepareForReuse() {
        super.prepareForReuse()
        hover = false
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let r = row else { return }
        let left: CGFloat = (r.group == nil ? 16 : 28) + (r.kind == .pane ? 14 : 0), w = bounds.width, h = bounds.height
        let z: CGFloat = r.kind == .tab ? 24 : 16
        let bar = r.kind == .tab && context != nil
        icon.frame = NSRect(x: left, y: (h - z) / 2 - (bar ? 2 : 0), width: z, height: z)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [track, full] { l.isHidden = !bar }
        track.frame = NSRect(x: left + 1, y: h - 7.5, width: z - 2, height: 2)
        full.frame = NSRect(x: left + 1, y: h - 7.5, width: max((z - 2) * CGFloat(context ?? 0) / 100, 2), height: 2)
        full.backgroundColor = Gauge.color(context ?? 0).cgColor
        CATransaction.commit()
        let x = left + z + 8, room = max(w - x - 34, 10)
        if r.kind == .tab {
            name.frame = NSRect(x: x, y: 5, width: room, height: 17)
            detail.frame = NSRect(x: x, y: 21, width: max(w - x - 16, 10), height: 15)
        } else {
            name.frame = NSRect(x: x, y: (h - 16) / 2, width: room, height: 16)
        }
        let y = r.kind == .tab ? 13.5 : h / 2
        dot.frame = NSRect(x: w - 31, y: y - 8, width: 16, height: 16)
        close.frame = NSRect(x: w - 31, y: y - 9, width: 18, height: 18)
    }

    func fill(_ r: SideRow, _ c: Controller) {
        self.c = c
        let all = r.kind == .pane || r.kind == .tab ? r.session.map { [$0] } ?? [] : r.item.sessions
        let live = all.compactMap { c.session($0) }
        let one = live.first
        var (title, sub) = ("", "")
        switch r.kind {
        case .group:
            title = r.item.name + (r.item.collapsed && !live.isEmpty ? "  \(live.count)" : "")
            icon.image = NSImage(systemSymbolName: r.item.collapsed ? "folder.fill" : "folder", accessibilityDescription: r.item.collapsed ? "Closed group" : "Open group")!
                .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold).applying(.init(paletteColors: [Tint.color(r.item.color) ?? .secondaryLabelColor])))
        case .split:
            title = c.title(r.item)
            icon.image = SideCell.map(r.item.root!, active: r.item.id == c.tab?.id ? c.focused : nil)
        case .tab, .pane:
            title = one.map { r.kind == .pane ? $0.name + "  ·  " + $0.label : c.title(r.item) } ?? ""
            sub = one?.detail ?? ""
            icon.image = one?.kind.badge(r.kind == .tab ? 24 : 16)
        }
        if r.kind == .tab || r.kind == .split, r.item.private ?? false { icon.image = Veil.mark(icon.image, open: !c.isLocked(r.item)) }
        let front = r.kind == .pane && r.session == c.focused && r.item.id == c.tab?.id
        name.font = .systemFont(ofSize: r.kind == .tab ? 13 : 12, weight: r.kind == .group || r.kind == .split || front ? .semibold : r.kind == .tab ? .medium : .regular)
        name.textColor = r.kind == .group || (r.kind == .pane && !front) ? .secondaryLabelColor : .labelColor
        if name.stringValue != title { name.stringValue = title }
        if detail.stringValue != sub { detail.stringValue = sub }
        detail.isHidden = r.kind != .tab
        // An open group and a split leave it to their sessions.
        let speaks = r.kind == .tab || r.kind == .pane || (r.kind == .group && r.item.collapsed)
        let top = live.map(c.look).max { ($0.muted ? 0 : 1, $0.doing.rank) < ($1.muted ? 0 : 1, $1.doing.rank) } ?? .init()
        let look = speaks ? top : .init(muted: r.item.mute == "all")
        dot.set(look)
        dot.isHidden = hover
        detail.textColor = look.doing.needs && !look.muted ? look.doing.color.blended(withFraction: 0.35, of: .white) : .secondaryLabelColor
        let ctx = c.world.layout.on("context") ? one?.context : nil
        if ctx != context {
            context = ctx
            needsLayout = true
        }
        close.toolTip = r.kind == .group ? "End the group's sessions" : r.kind == .split ? "End all \(live.count) sessions" : "End session"
        toolTip = one.map { r.kind == .tab || r.kind == .pane ? "\($0.name)\n\($0.detail)\n" + ($0.hidden ?? false ? "" : "\($0.folder)\n") + $0.words + ($0.ago.isEmpty ? "" : " for \($0.ago)") + ($0.context.map { ", context \($0)% full" } ?? "") + ($0.git.isEmpty ? "" : "\n" + $0.git) : nil } ?? nil
        setAccessibilityLabel([title, sub, look.doing == .idle ? "" : one?.doing == look.doing ? one!.words : look.doing.words].filter { !$0.isEmpty }.joined(separator: ", "))
        if row != r {
            row = r
            needsLayout = true
        }
    }

    /// The split, drawn small, with the session in use filled.
    static func map(_ root: Node, active: Int?) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: true) { r in
            root.rects(r.insetBy(dx: 0.5, dy: 1.5), gap: 1.5, { s, f in
                NSColor.white.withAlphaComponent(s == active ? 0.95 : 0.4).setFill()
                NSBezierPath(roundedRect: f, xRadius: 1.5, yRadius: 1.5).fill()
            })
            return true
        }
    }

    @objc private func end() {
        guard let r = row, let c else { return }
        if r.kind == .group, r.item.tabs.isEmpty { return Service.edit("ungroup", ["id": r.item.id]) }
        c.end(r.kind == .pane || r.kind == .tab ? [r.session!] : r.item.sessions)
    }
}

/// The spaces along the bottom.
final class SpaceBar: NSView {
    private unowned let c: Controller
    private var buttons: [SpaceButton] = []
    private let plus = NSButton()

    init(_ c: Controller) {
        self.c = c
        super.init(frame: .zero)
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New space")
        plus.isBordered = false
        plus.refusesFirstResponder = true
        plus.contentTintColor = .tertiaryLabelColor
        plus.toolTip = "New space"
        plus.target = self
        plus.action = #selector(add)
        addSubview(plus)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update() {
        let all = c.world.layout.shown
        while buttons.count > all.count { buttons.removeLast().removeFromSuperview() }
        while buttons.count < all.count {
            let b = SpaceButton(c)
            buttons.append(b)
            addSubview(b)
        }
        for (i, s) in all.enumerated() { buttons[i].set(s, i) }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let n = CGFloat(buttons.count + 1), z = min(30, (bounds.width - 20) / n), left = (bounds.width - z * n) / 2
        for (i, v) in (buttons + [plus]).enumerated() { v.frame = NSRect(x: left + CGFloat(i) * z, y: (bounds.height - 28) / 2, width: z, height: 28) }
    }

    @objc private func add() { c.palette.open(c.newSpace(), over: window) }
}

private final class SpaceButton: NSView {
    private unowned let c: Controller
    private var space: Space?
    private var on = false, target = false
    private let state = StateView(small: true)

    init(_ c: Controller) {
        self.c = c
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        addSubview(state)
        registerForDraggedTypes([.gmux])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ s: Space, _ i: Int) {
        let live = s.sessions.compactMap { c.session($0) }
        (space, on) = (s, s.id == c.current?.id)
        let top = live.filter { $0.attention || $0.doing == .working }.map(\.doing).max { $0.rank < $1.rank } ?? .idle
        state.set(.init(doing: top))
        let tip = s.name + (i < 9 ? "  ⌃\(i + 1)" : "")
        if toolTip != tip { toolTip = tip }
        setAccessibilityLabel(s.name + (top == .idle ? "" : ", " + top.words) + (s.mute.isEmpty ? "" : ", muted"))
        needsDisplay = true
    }

    override func draw(_: NSRect) {
        guard let s = space else { return }
        let color = Tint.color(s.color) ?? .controlAccentColor
        if on || target {
            color.withAlphaComponent(target ? 0.7 : 0.35).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        let i = Icon.image(s.icon, 16, on ? .white : color.withAlphaComponent(0.8)), z = i.size
        i.draw(in: NSRect(x: (bounds.width - z.width) / 2, y: (bounds.height - z.height) / 2, width: z.width, height: z.height), from: .zero, operation: .sourceOver, fraction: on ? 1 : 0.8)
    }

    override func layout() {
        super.layout()
        state.frame = NSRect(x: bounds.maxX - 10, y: bounds.maxY - 10, width: 8, height: 8)
    }

    override func mouseDown(with e: NSEvent) { if let space, !e.modifierFlags.contains(.control) { c.go(space.id) } }
    override func accessibilityPerformPress() -> Bool {
        if let space { c.go(space.id) }
        return true
    }
    override func menu(for _: NSEvent) -> NSMenu? {
        if let space { c.menuSpace(space) }
        return nil
    }

    private func mark(_ t: Bool) {
        target = t
        needsDisplay = true
    }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation {
        guard Cargo.read(i) != nil, !on else { return [] }
        mark(true)
        return .move
    }
    override func draggingExited(_: NSDraggingInfo?) { mark(false) }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        mark(false)
        guard let space, let cargo = Cargo.read(i) else { return false }
        switch cargo {
        case let .item(id): c.send(id, to: space.id)
        case let .session(x): c.takeOut(x) { [c] in c.send($0, to: space.id) }
        }
        return true
    }
}

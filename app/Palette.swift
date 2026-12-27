import AppKit

/// One line in the panel.
struct Entry {
    enum Action {
        case run(() -> Void)
        case page(Page)
        /// Does it and stays open.
        case toggle(() -> Void)
        /// Puts this in the field, to go on writing.
        case fill(String)
    }

    var icon: NSImage?
    let title: String
    var detail = ""
    var keys = ""
    /// Extra words to find it by.
    var also = ""
    var action: Action
    fileprivate(set) var folder: Folder?
    /// What the right arrow writes.
    var complete: String?

    init(_ icon: NSImage?, _ title: String, _ detail: String = "", keys: String = "", also: String = "", folder: Folder? = nil, _ action: Action) {
        (self.icon, self.title, self.detail, self.keys, self.also, self.action, self.folder, complete) = (icon, title, detail, keys, also, action, folder, folder.map { $0.shown + "/" })
    }

    init(_ icon: NSImage?, _ title: String, _ action: Action) { self.init(icon, title, "", action) }

    static func filter(_ q: String, _ all: [Entry]) -> [Entry] {
        let words = Folder.words(q)
        guard !words.isEmpty else { return all }
        return all.enumerated().compactMap { i, e in Folder.score(words, Folder.key(e.title), Folder.key(e.title + " " + e.detail + " " + e.also)).map { (e, $0, i) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map(\.0)
    }
}

/// What the panel shows; pages open pages, Escape or Delete goes back.
final class Page {
    let placeholder: String
    var text: String
    var hint = "⏎ choose"
    let entries: (String) -> [Entry]
    var chips: [String] = []
    var chip = 0
    var onChip: (Int) -> Void = { _ in }

    init(_ placeholder: String, text: String = "", _ entries: @escaping (String) -> [Entry]) {
        (self.placeholder, self.text, self.entries) = (placeholder, text, entries)
    }

    /// A fixed list, searched as you type.
    static func list(_ placeholder: String, _ list: @escaping () -> [Entry]) -> Page {
        var all: [Entry]?       // made when it is first shown
        return Page(placeholder) { q in
            if all == nil { all = list() }
            return Entry.filter(q, all ?? [])
        }
    }

    /// Asks for one line of text.
    static func ask(_ placeholder: String, _ text: String = "", verb: String, empty: String? = nil, _ done: @escaping (String) -> Void) -> Page {
        Page(placeholder, text: text) { q in
            let q = q.trimmingCharacters(in: .whitespaces)
            if q.isEmpty { return empty.map { [Entry(nil, $0, .run { done("") })] } ?? [] }
            return [Entry(NSImage(systemSymbolName: "return", accessibilityDescription: nil), "\(verb) “\(q)”", .run { done(q) })]
        }
    }
}

/// The panel for everything done by keyboard: folders, commands, colours.
final class Palette: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 452), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: true)
    private let field = NSTextField(), table = NSTableView(), scroll = NSScrollView(), hint = KeyCaps(), row = NSStackView(), light = About.Light()
    /// Of the space in use.
    var tone: () -> NSColor = { Help.lilac }
    private var tint: NSColor { tone() }
    private var chips: [NSButton] = []
    private var pages: [Page] = []
    private(set) var shown: [Entry] = []
    var window: NSWindow { panel }

    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self

        let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 18, weight: .medium)
        icon.contentTintColor = Help.lilac
        field.font = Help.rounded(22, .medium)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true

        table.addTableColumn(NSTableColumn(identifier: .init("f")))
        table.headerView = nil
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.rowHeight = 40
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.target = self
        table.action = #selector(clicked)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        row.spacing = 5
        // Between what is written, what is found and what the keys do.
        let rules = [NSView(), NSView()], body = NSView()
        for r in rules {
            r.wantsLayer = true
            r.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
            r.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(r)
            NSLayoutConstraint.activate([r.heightAnchor.constraint(equalToConstant: 1), r.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 18), r.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -18)])
        }
        for v in [icon, field, scroll, row, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 20), icon.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 22),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), field.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -20),
            field.topAnchor.constraint(equalTo: body.topAnchor, constant: 18),
            rules[0].topAnchor.constraint(equalTo: field.bottomAnchor, constant: 13), rules[1].bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -47),
            scroll.topAnchor.constraint(equalTo: rules[0].bottomAnchor, constant: 6), scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -4), scroll.bottomAnchor.constraint(equalTo: rules[1].topAnchor, constant: -5),
            row.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16), row.centerYAnchor.constraint(equalTo: body.bottomAnchor, constant: -24),
            hint.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -20), hint.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        panel.contentView = Glass.view(body, NSSize(width: 640, height: 452), radius: 26, light: light)
        panel.setContentSize(NSSize(width: 640, height: 452))
    }

    func open(_ p: Page, over window: NSWindow?) {
        pages = [p]
        let area = window.flatMap { $0.isVisible ? $0.frame : nil } ?? NSScreen.main?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: area.midX - 320, y: area.minY + area.height * 0.58 - 226))
        let new = !panel.isVisible
        light.tone(tint)
        table.enumerateAvailableRowViews { [self] v, _ in
            (v as? GlassRow)?.tint = tint
            v.needsDisplay = true
        }
        load()
        if Controller.test == nil { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
        load()
        if new { Glass.pop(panel.contentView) }
    }

    /// Shows the last page from its start.
    private func load() {
        guard let p = pages.last else { return }
        field.placeholderString = p.placeholder
        field.setAccessibilityLabel(p.placeholder)
        field.stringValue = p.text
        hint.set(p.hint + (pages.count > 1 ? "   esc back" : ""), words: true)
        row.isHidden = p.chips.isEmpty
        if !p.chips.isEmpty, p.chips != chips.map(\.title) {
            chips.forEach { $0.removeFromSuperview() }
            chips = p.chips.enumerated().map { i, t in
                let b = NSButton(title: t, target: self, action: #selector(choose(_:)))
                b.tag = i
                b.refusesFirstResponder = true
                b.isBordered = false
                b.wantsLayer = true
                b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width + 18).isActive = true
                b.heightAnchor.constraint(equalToConstant: 24).isActive = true
                row.addArrangedSubview(b)
                return b
            }
        }
        mark()
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        reload()
    }

    func close() {
        panel.orderOut(nil)
        pages = []
    }

    func windowDidResignKey(_: Notification) { close() }

    /// `keep`: nothing was typed, only the list has changed. The same line stays
    /// chosen, or Return would do something else than what was looked at.
    func reload(keep: Bool = false) {
        guard let p = pages.last else { return }
        let at = table.selectedRow, chosen = keep && at > 0 && shown.indices.contains(at) ? shown[at] : nil
        let was = numberOfRows(in: table)
        shown = p.entries(field.stringValue)
        // The rows stay and get new text. AppKit keeps a little of every row
        // that is taken out and put in again, and this happens with each key.
        let now = numberOfRows(in: table)
        if table.numberOfRows != was { table.reloadData() } else if now > was { table.insertRows(at: IndexSet(was..<now)) } else if now < was { table.removeRows(at: IndexSet(now..<was)) }
        table.enumerateAvailableRowViews { [self] v, r in (v.view(atColumn: 0) as? EntryRow).map { fill($0, r) } }
        if !shown.isEmpty {
            guard let chosen else {
                table.selectRowIndexes([0], byExtendingSelection: false)
                return table.scrollRowToVisible(0)
            }
            guard let r = shown.firstIndex(where: { $0.title == chosen.title && $0.detail == chosen.detail }) else { return table.deselectAll(nil) }
            table.selectRowIndexes([r], byExtendingSelection: false)
            table.scrollRowToVisible(r)
        }
    }

    private func back() {
        pages.removeLast()
        if pages.isEmpty { close() } else { load() }
    }

    private func mark() {
        for b in chips {
            Glass.chip(b, on: b.tag == pages.last?.chip, tint)
        }
    }

    private func move(_ by: Int) {
        guard !shown.isEmpty else { return }
        let r = min(max(table.selectedRow + by, 0), shown.count - 1)
        table.selectRowIndexes([r], byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    private func pick() {
        guard shown.indices.contains(table.selectedRow) else { return NSSound.beep() }
        switch shown[table.selectedRow].action {
        case let .run(f):
            close()
            f()
        case let .page(p):
            pages.append(p)
            load()
        case let .toggle(f): f()
        case let .fill(t): write(t)
        }
    }

    private func write(_ t: String) {
        field.stringValue = t
        field.currentEditor()?.selectedRange = NSRange(location: (t as NSString).length, length: 0)
        reload()
    }

    /// Something changed: the same lines, with what is true now.
    func renew() {
        guard panel.isVisible, shown.contains(where: { if case .toggle = $0.action { true } else { false } }) else { return }
        let r = table.selectedRow
        reload()
        if shown.indices.contains(r) { table.selectRowIndexes([r], byExtendingSelection: false) }
    }

    var chosen: Int { table.selectedRow }
    func down(_ by: Int) { move(by) }
    func press() { pick() }        // for the self-test

    func type(_ s: String) {        // for the self-test
        field.stringValue = s
        reload()
    }

    private func chip(_ i: Int) {
        guard let p = pages.last, !p.chips.isEmpty else { return }
        p.chip = (i + p.chips.count) % p.chips.count
        p.onChip(p.chip)
        mark()
    }

    @objc private func clicked() { if shown.indices.contains(table.clickedRow) { pick() } }
    @objc private func choose(_ b: NSButton) { chip(b.tag) }

    func controlTextDidChange(_: Notification) { reload() }

    func control(_: NSControl, textView t: NSTextView, doCommandBy s: Selector) -> Bool {
        guard let p = pages.last else { return false }
        switch s {
        case #selector(NSResponder.moveDown), #selector(NSResponder.moveToEndOfParagraph): move(1)
        case #selector(NSResponder.moveUp): move(-1)
        case #selector(NSResponder.scrollPageDown), #selector(NSResponder.pageDown): move(7)
        case #selector(NSResponder.scrollPageUp), #selector(NSResponder.pageUp): move(-7)
        case #selector(NSResponder.insertNewline): pick()
        case #selector(NSResponder.cancelOperation): back()
        case #selector(NSResponder.deleteBackward) where t.string.isEmpty && pages.count > 1: back()
        case #selector(NSResponder.insertTab): chip(p.chip + 1)
        case #selector(NSResponder.insertBacktab): chip(p.chip - 1)
        case #selector(NSResponder.moveRight) where t.selectedRange().location == (t.string as NSString).length && shown.indices.contains(table.selectedRow) && shown[table.selectedRow].complete != nil:
            // Into the chosen folder, to go on from there.
            write(shown[table.selectedRow].complete!)
        default: return false
        }
        return true
    }

    /// Never fewer than fit in the panel; the rest are empty.
    func numberOfRows(in _: NSTableView) -> Int { max(shown.count, 8) }
    func tableView(_: NSTableView, shouldSelectRow r: Int) -> Bool { shown.indices.contains(r) }

    func tableView(_ t: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        let r = t.makeView(withIdentifier: .init("r"), owner: nil) as? GlassRow ?? GlassRow()
        r.identifier = .init("r")
        r.tint = tint
        return r
    }

    func tableView(_ t: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let cell = t.makeView(withIdentifier: .init("f"), owner: nil) as? EntryRow ?? EntryRow()
        fill(cell, row)
        return cell
    }

    private func fill(_ cell: EntryRow, _ row: Int) {
        cell.isHidden = !shown.indices.contains(row)
        guard !cell.isHidden else { return }
        let e = shown[row]
        cell.icon.image = e.icon
        cell.name.stringValue = e.title
        cell.detail.stringValue = e.detail
        cell.keys.set(e.keys)
    }
}

private final class EntryRow: NSTableCellView {
    let icon = NSImageView(), name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: ""), keys = KeyCaps()

    init() {
        super.init(frame: .zero)
        identifier = .init("f")
        icon.contentTintColor = Help.lilac
        name.font = .systemFont(ofSize: 14, weight: .medium)
        name.textColor = .white
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Glass.soft
        detail.lineBreakMode = .byTruncatingHead
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        for v in [icon, name, detail, keys] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), icon.widthAnchor.constraint(equalToConstant: 20),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 16), detail.trailingAnchor.constraint(equalTo: keys.leadingAnchor, constant: -8),
            keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// The folders to start in, known from last time and refreshed on opening.
final class Folders {
    private(set) var all: [Folder] = []
    private static let icon = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)!.withSymbolConfiguration(.init(paletteColors: [.controlAccentColor]))

    func refresh(_ changed: @escaping () -> Void = {}) {
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Service.run(["dirs"]).out.split(separator: "\n").map { Folder(String($0)) }
            DispatchQueue.main.async {
                guard self.all.map(\.path) != list.map(\.path) else { return }
                self.all = list
                changed()
            }
        }
    }

    /// `home`: the space's own folder; it and what is in it come first.
    func page(_ placeholder: String, home: String, _ done: @escaping (Folder) -> Void) -> Page {
        Page(placeholder) { [self] q in
            var list = q.hasPrefix("/") || q.hasPrefix("~") ? Folder.complete(q) : Folder.search(q, in: all)
            if q.isEmpty, !home.isEmpty {
                list = [Folder(home)] + list.filter { $0.path.hasPrefix(home + "/") } + list.filter { $0.path != home && !$0.path.hasPrefix(home + "/") }
            }
            return list.map { f in Entry(Folders.icon, f.name.isEmpty ? "/" : f.name, (f.shown as NSString).deletingLastPathComponent, folder: f, .run { done(f) }) }
        }
    }
}

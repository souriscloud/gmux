import AppKit

/// What a right click or a small button brings: the commands of one thing, on
/// glass. The window below keeps the keyboard, and what is pressed meanwhile
/// is for the menu.
final class Menu: NSObject {
    struct Head {
        let icon: NSImage?, title: String, sub: String
    }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    private final class Row: NSView {
        private let icon = NSImageView(), label = NSTextField(labelWithString: ""), keys = KeyCaps(), more = NSImageView()
        private(set) var command: Command?
        var tint = Help.lilac
        var onOver: () -> Void = {}, onPress: () -> Void = {}
        var on = false { didSet { if on != oldValue { paint() } } }
        private var ends = false

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 9
            layer?.cornerCurve = .continuous
            label.font = Help.rounded(13, .medium)
            label.lineBreakMode = .byTruncatingTail
            icon.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
            more.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            more.symbolConfiguration = .init(pointSize: 9, weight: .bold)
            more.contentTintColor = Glass.faint
            for v in [icon, label, keys, more] as [NSView] { addSubview(v) }
            setAccessibilityElement(true)
            setAccessibilityRole(.menuItem)
            // Also with the button held down, as in every menu.
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect, .enabledDuringMouseDrag], owner: self))
        }

        required init?(coder: NSCoder) { fatalError() }

        /// Returns how wide it wants to be.
        func set(_ given: Command, _ tint: NSColor, _ front: Bool) -> CGFloat {
            var c = given
            if !front { c.keys = "" }
            (command, self.tint, ends) = (c, tint, c.ends)
            icon.image = c.icon
            label.stringValue = c.title
            keys.set(c.keys)
            keys.isHidden = c.keys.isEmpty
            if case .page = c.action { more.isHidden = !c.keys.isEmpty } else { more.isHidden = true }
            setAccessibilityLabel(c.title)
            on = false
            paint()
            needsLayout = true
            return 48 + label.intrinsicContentSize.width + (c.keys.isEmpty ? 24 : keys.intrinsicContentSize.width + 30)
        }

        private func paint() {
            let red = NSColor(srgbRed: 1, green: 0.52, blue: 0.54, alpha: 1)
            layer?.backgroundColor = on ? (ends ? NSColor.systemRed.withAlphaComponent(0.5) : tint.withAlphaComponent(0.5)).cgColor : nil
            label.textColor = ends && !on ? red : .white
            icon.contentTintColor = ends && !on ? red : on ? .white : Glass.soft
        }

        override func layout() {
            super.layout()
            let h = bounds.height, k = keys.isHidden ? 0 : keys.intrinsicContentSize.width, t = label.intrinsicContentSize.height
            icon.frame = NSRect(x: 10, y: (h - 18) / 2, width: 20, height: 18)
            keys.frame = NSRect(x: bounds.width - k - 10, y: (h - 18) / 2, width: k, height: 18)
            more.frame = NSRect(x: bounds.width - 21, y: (h - 12) / 2, width: 12, height: 12)
            label.frame = NSRect(x: 38, y: (h - t) / 2, width: max(bounds.width - 38 - (k > 0 ? k + 18 : 24), 0), height: t)
        }

        override func mouseEntered(with _: NSEvent) { onOver() }
        override func mouseMoved(with _: NSEvent) { if !on { onOver() } }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onPress() } }
        override func hitTest(_ p: NSPoint) -> NSView? { superview.map { bounds.contains(convert(p, from: $0)) } ?? false ? self : nil }
        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }
    }

    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let light = About.Light(), scroll = NSScrollView(), list = Flipped(), icon = NSImageView(), title = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: "")
    /// Made once and used again.
    private var pool: [Row] = [], lines: [NSView] = [], rows: [Row] = []
    private var chosen: Int?, since = 0.0, from = NSPoint.zero, watching: [Any] = []
    private var go: (Command) -> Void = { _ in }, front = false
    var isVisible: Bool { panel.isVisible }
    var number: Int { panel.windowNumber }
    var titles: [String] { panel.isVisible ? rows.compactMap(\.command?.title) : [] }
    var shortcuts: Int { rows.filter { !($0.command?.keys.isEmpty ?? true) }.count }
    var current: String { chosen.flatMap { rows[$0].command?.title } ?? "" }

    override init() {
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        title.font = Help.rounded(13.5, .bold)
        title.textColor = .white
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = Glass.soft
        for t in [title, sub] { t.lineBreakMode = .byTruncatingTail }
        icon.imageScaling = .scaleProportionallyDown
        for v in [icon, title, sub] as [NSView] { list.addSubview(v) }
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.autoresizingMask = [.width, .height]
        let body = NSView()
        body.addSubview(scroll)
        panel.contentView = Glass.view(body, NSSize(width: 280, height: 200), radius: 18, light: light)
        list.setAccessibilityRole(.menu)
    }

    /// `at` on the screen: its upper left corner, unless there is no room.
    /// `front`: it is about what has the keyboard, so the shortcuts mean the same.
    func show(_ head: Head?, _ groups: [[Command]], front: Bool, at p: NSPoint, _ tint: NSColor, _ go: @escaping (Command) -> Void) {
        close()
        // What ends something comes last, wherever it was.
        let all = (groups.map { $0.filter { !$0.ends } } + [groups.flatMap { $0 }.filter(\.ends)]).filter { !$0.isEmpty }
        guard !all.isEmpty else { return }
        (self.go, self.front) = (go, front)
        light.tone(tint)
        rows = []
        lines.forEach { $0.isHidden = true }
        var y: CGFloat = 7, wide: CGFloat = 200, n = 0
        for v in [icon, title, sub] as [NSView] { v.isHidden = head == nil }
        if let head {
            (icon.image, title.stringValue, sub.stringValue) = (head.icon, head.title, head.sub)
            sub.isHidden = head.sub.isEmpty
            wide = max(wide, min(title.intrinsicContentSize.width + 70, 300))
            y = 52
        }
        var bars: [(NSView, CGFloat)] = []
        for (i, g) in all.enumerated() {
            if i > 0 || head != nil {
                if n == lines.count {
                    let l = NSView()
                    l.wantsLayer = true
                    l.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.13).cgColor
                    lines.append(l)
                    list.addSubview(l)
                }
                lines[n].isHidden = false
                bars.append((lines[n], y + 4))
                n += 1
                y += 9
            }
            for c in g {
                let k = rows.count
                if k == pool.count {
                    let r = Row()
                    r.onOver = { [weak self] in self?.choose(k) }
                    r.onPress = { [weak self] in self?.press(k) }
                    pool.append(r)
                    list.addSubview(r)
                }
                let r = pool[k]
                r.isHidden = false
                wide = max(wide, r.set(c, tint, front))
                r.frame.origin.y = y
                rows.append(r)
                y += 28
            }
        }
        for r in pool.dropFirst(rows.count) { r.isHidden = true }
        let w = min(wide + 14, 400).rounded(.up), full = y + 7
        for r in rows { r.frame = NSRect(x: 7, y: r.frame.minY, width: w - 14, height: 28) }
        for (l, at) in bars { l.frame = NSRect(x: 17, y: at, width: w - 34, height: 1) }
        icon.frame = NSRect(x: 15, y: 13, width: 26, height: 26)
        let alone = sub.isHidden
        title.frame = NSRect(x: 50, y: alone ? 17 : 10, width: w - 64, height: 18)
        sub.frame = NSRect(x: 50, y: 28, width: w - 64, height: 15)
        list.frame = NSRect(x: 0, y: 0, width: w, height: full)

        let area = (NSScreen.screens.first { $0.frame.contains(p) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let h = min(full, area.height - 12)
        var at = NSPoint(x: min(max(p.x, area.minX + 6), area.maxX - w - 6), y: p.y - h)
        // No room below: upwards from there, or as far down as it goes.
        if at.y < area.minY + 6 { at.y = p.y + h <= area.maxY - 6 ? p.y : area.minY + 6 }
        panel.setFrame(NSRect(origin: at, size: NSSize(width: w, height: h)), display: false)
        scroll.frame = scroll.superview?.bounds ?? .zero
        list.scroll(.zero)
        chosen = nil
        (since, from) = (CACurrentMediaTime(), NSEvent.mouseLocation)
        if Controller.test == nil { panel.orderFrontRegardless() } else { panel.orderBack(nil) }
        Glass.pop(panel.contentView)
        watch()
    }

    func close() {
        guard panel.isVisible || !watching.isEmpty else { return }
        watching.forEach(NSEvent.removeMonitor)
        watching = []
        panel.orderOut(nil)
        chosen = nil
    }

    private func choose(_ i: Int?) {
        guard i != chosen else { return }
        if let chosen, rows.indices.contains(chosen) { rows[chosen].on = false }
        chosen = i
        if let i, rows.indices.contains(i) {
            rows[i].on = true
            rows[i].scrollToVisible(rows[i].bounds)
        }
    }

    private func press(_ i: Int) {
        guard rows.indices.contains(i), let c = rows[i].command else { return }
        close()
        go(c)
    }

    /// The row below the pointer, if one is.
    private func under() -> Int? {
        let p = NSEvent.mouseLocation
        guard panel.frame.contains(p) else { return nil }
        let at = list.convert(panel.convertPoint(fromScreen: p), from: nil)
        return rows.firstIndex { $0.frame.contains(at) }
    }

    func key(_ e: NSEvent) -> Bool {
        let n = rows.count
        switch e.keyCode {
        case 125: choose(chosen.map { ($0 + 1) % n } ?? 0)
        case 126: choose(chosen.map { ($0 + n - 1) % n } ?? n - 1)
        case 36, 76, 49: if let chosen { press(chosen) } else { NSSound.beep() }
        case 53: close()
        default:
            if e.modifierFlags.contains(.command) {
                // It would hit what is in front, not what this menu is about.
                close()
                return !front
            }
            guard let k = e.charactersIgnoringModifiers?.lowercased(), !k.isEmpty else { return true }
            let all = rows.indices.filter { rows[$0].command?.title.lowercased().hasPrefix(k) ?? false }
            if let i = all.first(where: { $0 > chosen ?? -1 }) ?? all.first { choose(i) }
        }
        return true
    }

    private func watch() {
        let some: [Any?] = [
            NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .rightMouseDragged, .rightMouseUp]) { [weak self] e in
                guard let self, self.panel.isVisible else { return e }
                switch e.type {
                case .keyDown: return self.key(e) ? nil : e
                case .rightMouseDragged:
                    self.choose(self.under())
                    return nil
                case .rightMouseUp:
                    // Held down, moved there and let go.
                    let p = NSEvent.mouseLocation
                    if CACurrentMediaTime() - self.since > 0.3 || hypot(p.x - self.from.x, p.y - self.from.y) > 8, let i = self.under() { self.press(i) }
                    return e
                default:
                    if e.window === self.panel { return e }
                    self.close()
                    // Another menu may be wanted there; a plain click only puts this one away.
                    return e.type == .rightMouseDown || e.modifierFlags.contains(.control) ? e : nil
                }
            },
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in self?.close() },
        ]
        watching = some.compactMap { $0 }
    }
}

extension Command {
    /// Takes something away.
    var ends: Bool { title.hasPrefix("End ") || title.hasPrefix("Delete ") }
}

extension Controller {
    /// A menu where the pointer is, or below a button.
    func bring(_ head: Menu.Head?, _ groups: [[Command]], front: Bool = true, below v: NSView? = nil) {
        var p = NSEvent.mouseLocation
        if let v, let w = v.window {
            let r = w.convertToScreen(v.convert(v.bounds, to: nil))
            p = NSPoint(x: r.minX - 6, y: r.minY - 5)
        }
        menus.show(head, groups, front: front, at: p, tint) { [weak self] c in
            guard let self else { return }
            switch c.action {
            case let .toggle(f), let .run(f): f()
            case let .page(p): self.palette.open(p, over: self.window)
            case .fill: break       // only in the palette
            }
        }
    }

    func menuSession(_ id: Int, tab t: Item? = nil) {
        guard let s = session(id) else { return }
        bring(.init(icon: s.kind.badge(26), title: s.name, sub: s.detail), [sessionCommands(id), t.map(tabCommands) ?? []], front: id == focused)
    }

    func menuTab(_ t: Item) { bring(.init(icon: SideCell.map(t.root!, active: nil), title: title(t), sub: "\(t.sessions.count) sessions"), [tabCommands(t)], front: t.id == tab?.id) }
    func menuGroup(_ g: Item) {
        let i = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 17, weight: .semibold).applying(.init(paletteColors: [Tint.color(g.color) ?? .white])))
        bring(.init(icon: i, title: g.name, sub: "\(g.sessions.count) session\(g.sessions.count == 1 ? "" : "s")"), [groupCommands(g)])
    }
    func menuSpace(_ s: Space, below v: NSView? = nil) {
        bring(.init(icon: Icon.image(s.icon, 22, Tint.color(s.color) ?? .white), title: s.name, sub: "\(s.sessions.count) session\(s.sessions.count == 1 ? "" : "s")"), [spaceCommands(s)], front: s.id == current?.id, below: v)
    }
}

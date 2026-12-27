import AppKit

/// A small panel to name and colour what is in use: the session, its split,
/// its group or the space. Colours show at once; Escape takes them back.
final class Style: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    enum Kind: String { case session = "Session", split = "Split", group = "Group", space = "Space" }

    private struct Target {
        let kind: Kind, name: String, empty: String?
        /// Whose colour it is; a part of a split has none of its own.
        let colored: Int?, none: Bool
        var color: String
        let first: String
        let rename: (String) -> Void
    }

    private final class Panel: NSPanel {
        var onIcon: () -> Void = {}, onAgain: () -> Void = {}
        override var canBecomeKey: Bool { true }
        /// The menu's shortcuts are about the window behind.
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            guard e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "i": onIcon()
            case "r": onAgain()
            case "a": NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "c": NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x": NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "w", ".": resignKey()
            default: return false
            }
            return true
        }
    }

    private unowned let c: Controller
    private let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 168), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: true)
    private let field = NSTextField(), kinds = NSStackView(), dots = NSStackView(), icon = NSButton(), hint = NSTextField(labelWithString: "")
    private var targets: [Target] = [], at = 0, written: [String] = []
    private var space: Int?
    var isVisible: Bool { panel.isVisible }
    var number: Int { panel.windowNumber }
    var kind: Kind? { targets.indices.contains(at) ? targets[at].kind : nil }

    init(_ c: Controller) {
        self.c = c
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        panel.onIcon = { [weak self] in self?.pickIcon() }
        panel.onAgain = { [weak self] in self?.turn(1) }
        field.font = .systemFont(ofSize: 24, weight: .semibold)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true
        icon.isBordered = false
        icon.refusesFirstResponder = true
        icon.target = self
        icon.action = #selector(pickIcon)
        icon.toolTip = "Change the icon"
        kinds.spacing = 4
        dots.spacing = 7
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        let body = NSView()
        for v in [kinds, icon, field, dots, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            kinds.topAnchor.constraint(equalTo: body.topAnchor, constant: 14), kinds.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16),
            icon.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 20), icon.centerYAnchor.constraint(equalTo: field.centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 28), icon.heightAnchor.constraint(equalToConstant: 28),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), field.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -20), field.topAnchor.constraint(equalTo: body.topAnchor, constant: 48),
            dots.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 20), dots.topAnchor.constraint(equalTo: body.topAnchor, constant: 96), dots.heightAnchor.constraint(equalToConstant: 26),
            hint.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 20), hint.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -14),
        ])
        let glass = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 500, height: 168))
        glass.cornerRadius = 22
        glass.contentView = body
        panel.contentView = glass
    }

    /// `item`: a tab or group, `part`: a session; without either, what is in use.
    func open(_ first: Kind? = nil, item: Item? = nil, part: Int? = nil) {
        let l = c.world.layout
        let tab = part.flatMap { l.tab(with: $0) } ?? item.flatMap { $0.group ? nil : $0 } ?? (item == nil ? c.tab : nil)
        let session = (part ?? tab.flatMap { t in c.focused.flatMap { t.sessions.contains($0) ? $0 : nil } ?? t.sessions.first }).flatMap(c.session)
        let group = item.flatMap { $0.group ? $0 : nil } ?? l.group(of: tab?.id)
        targets = []
        if let session, let tab {
            targets.append(Target(kind: .session, name: session.name, empty: "Named after its folder", colored: tab.isSplit ? nil : tab.id, none: true, color: tab.color, first: tab.color) { Service.change(["rename", String(session.id), $0]) })
        }
        func set(_ id: Int) -> (String) -> Void { { Service.edit("set", ["id": id, "name": $0]) } }
        if let tab, tab.isSplit { targets.append(Target(kind: .split, name: tab.name, empty: "Named after its sessions", colored: tab.id, none: true, color: tab.color, first: tab.color, rename: set(tab.id))) }
        if let group { targets.append(Target(kind: .group, name: group.name, empty: nil, colored: group.id, none: true, color: group.color, first: group.color, rename: set(group.id))) }
        if let s = c.current {
            space = s.id
            targets.append(Target(kind: .space, name: s.name, empty: nil, colored: s.id, none: false, color: s.color, first: s.color, rename: set(s.id)))
        }
        guard !targets.isEmpty else { return NSSound.beep() }
        written = targets.map(\.name)
        at = targets.firstIndex { $0.kind == first } ?? 0
        let same = kinds.arrangedSubviews.map { ($0 as? NSButton)?.title ?? "" } == targets.map(\.kind.rawValue)
        if !same { kinds.arrangedSubviews.forEach { $0.removeFromSuperview() } }
        for (i, t) in targets.enumerated() where !same {
            let b = NSButton(title: t.kind.rawValue, target: self, action: #selector(choose(_:)))
            b.tag = i
            b.isBordered = false
            b.refusesFirstResponder = true
            b.wantsLayer = true
            b.layer?.cornerRadius = 7
            b.widthAnchor.constraint(equalToConstant: b.intrinsicContentSize.width + 18).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            kinds.addArrangedSubview(b)
        }
        let area = c.window.isVisible ? c.window.frame : NSScreen.main?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: area.midX - 250, y: area.minY + area.height * 0.62 - 84))
        show()
        if Controller.test == nil { panel.makeKeyAndOrderFront(nil) } else { panel.orderFront(nil) }
        show()
    }

    private var colors: [String] { (targets[at].none ? [""] : []) + Tint.names }

    private func show() {
        let t = targets[at]
        field.stringValue = written[at]
        field.placeholderString = t.empty ?? "Name"
        field.setAccessibilityLabel("Name of the \(t.kind.rawValue.lowercased())")
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        paint()
    }

    private func paint() {
        let t = targets[at], tint = Tint.color(t.color)
        for case let b as NSButton in kinds.arrangedSubviews {
            b.layer?.backgroundColor = (b.tag == at ? NSColor.white.withAlphaComponent(0.18) : .clear).cgColor
            b.contentTintColor = b.tag == at ? .white : .secondaryLabelColor
            b.setAccessibilityValue(b.tag == at ? "selected" : "")
        }
        let symbol = t.kind == .space ? c.world.layout.space(space)?.icon ?? "circle" : t.kind == .group ? "folder.fill" : t.kind == .split ? "rectangle.split.2x1.fill" : "terminal.fill"
        icon.image = Icon.image(symbol, 26, tint ?? .secondaryLabelColor)
        icon.isEnabled = t.kind == .space
        dots.isHidden = t.colored == nil
        // Made once. AppKit keeps a little of every view that comes and goes.
        if dots.arrangedSubviews.isEmpty {
            for n in [""] + Tint.names {
                let b = NSButton(image: Tint.swatch(Tint.color(n)), target: self, action: #selector(colour(_:)))
                b.identifier = .init(n)
                b.isBordered = false
                b.refusesFirstResponder = true
                b.wantsLayer = true
                b.layer?.cornerRadius = 13
                b.layer?.borderColor = NSColor.white.cgColor
                b.toolTip = n.isEmpty ? "No colour" : n.capitalized
                b.setAccessibilityLabel(b.toolTip)
                b.widthAnchor.constraint(equalToConstant: 26).isActive = true
                b.heightAnchor.constraint(equalToConstant: 26).isActive = true
                dots.addArrangedSubview(b)
            }
        }
        for b in dots.arrangedSubviews {
            let n = b.identifier?.rawValue ?? ""
            b.isHidden = !colors.contains(n)
            b.layer?.borderWidth = n == t.color ? 2 : 0
        }
        hint.stringValue = [targets.count > 1 ? "⇥ what to name" : nil, t.colored != nil ? "↑↓ colour" : "the colour belongs to the split", t.kind == .space ? "⌘I icon" : nil, "⏎ save", "esc undo"].compactMap { $0 }.joined(separator: "     ")
    }

    private func turn(_ by: Int) {
        written[at] = field.stringValue
        at = (at + by + targets.count) % targets.count
        show()
    }

    private func use(_ color: String) {
        guard let id = targets[at].colored, targets[at].color != color else { return }
        targets[at].color = color
        Service.edit("set", ["id": id, "color": color])
        paint()
    }

    private func step(_ by: Int) {
        guard targets[at].colored != nil else { return NSSound.beep() }
        let i = colors.firstIndex(of: targets[at].color) ?? (by > 0 ? -1 : 0)
        use(colors[(i + by + colors.count) % colors.count])
    }

    private func save() {
        written[at] = field.stringValue
        for (t, w) in zip(targets, written) {
            let w = w.trimmingCharacters(in: .whitespacesAndNewlines)
            if w != t.name, !w.isEmpty || t.empty != nil { t.rename(w) }
        }
        close()
    }

    private func undo() {
        for t in targets where t.color != t.first { if let id = t.colored { Service.edit("set", ["id": id, "color": t.first]) } }
        close()
    }

    private func close() {
        targets = []
        panel.orderOut(nil)
    }

    /// Clicking somewhere else keeps what was written.
    func windowDidResignKey(_: Notification) { if !targets.isEmpty { save() } }

    @objc private func choose(_ b: NSButton) { turn(b.tag - at) }
    @objc private func colour(_ b: NSButton) { use(b.identifier?.rawValue ?? "") }
    @objc private func pickIcon() {
        guard kind == .space, let id = space else { return NSSound.beep() }
        save()
        c.palette.open(c.icons { Service.edit("set", ["id": id, "icon": $0]) }, over: c.window)
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy s: Selector) -> Bool {
        guard !targets.isEmpty else { return false }
        switch s {
        case #selector(NSResponder.insertNewline(_:)): save()
        case #selector(NSResponder.cancelOperation(_:)): undo()
        case #selector(NSResponder.insertTab(_:)): turn(1)
        case #selector(NSResponder.insertBacktab(_:)): turn(-1)
        case #selector(NSResponder.moveDown(_:)): step(1)
        case #selector(NSResponder.moveUp(_:)): step(-1)
        default: return false
        }
        return true
    }

    /// For the self-test: what the keys do.
    func press(_ s: Selector) { _ = control(field, textView: NSTextView(), doCommandBy: s) }
    func write(_ s: String) { field.stringValue = s }
}

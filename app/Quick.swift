import AppKit
import Carbon.HIToolbox
import GhosttyKit

/// A terminal that comes down over any app and goes again, while what runs in
/// it goes on. Its sessions are ordinary ones, in a space of their own.
final class Quick: Frame {
    private unowned let c: Controller
    private let chips = NSStackView(), hint = KeyCaps(), light = About.Light()
    private var last: Int?, wanted: Int?, kept: Int?, starting = false
    private static let name = "Quick"

    init(_ c: Controller) {
        self.c = c
        super.init(NSRect(x: 0, y: 0, width: 1000, height: 420), [.borderless, .nonactivatingPanel, .fullSizeContentView, .resizable])
        // Below a dialog that asks about it.
        level = .floating
        minSize = NSSize(width: 480, height: 220)
        animationBehavior = .none
        chips.spacing = 6
        let glass = NSView()
        contentView = Glass.view(glass, NSSize(width: 1000, height: 420), radius: 26, light: light)
        for v in [chips, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(v)
        }
        hold(in: glass, top: 44)
        NSLayoutConstraint.activate([
            chips.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 14), chips.centerYAnchor.constraint(equalTo: glass.topAnchor, constant: 23),
            hint.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -16), hint.centerYAnchor.constraint(equalTo: chips.centerYAnchor), hint.leadingAnchor.constraint(greaterThanOrEqualTo: chips.trailingAnchor, constant: 12),
        ])
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    /// The space they are in, wherever it was moved to and whatever it is called now.
    private var space: Space? {
        c.world.layout.space(Controller.defaults.object(forKey: "quick") as? Int).flatMap { $0.isQuick ? $0 : nil } ?? c.world.layout.spaces.first(where: \.isQuick)
    }
    /// Not the private ones: those open in the main window only.
    private var sessions: [Int] { space?.sessions.filter { !c.isPrivate($0) } ?? [] }
    var here: Bool { isVisible }

    @objc func toggle() {
        if isVisible, isKeyWindow || Controller.test != nil { return leave() }
        guard c.connected else { return NSSound.beep() }
        if let id = last.flatMap({ sessions.contains($0) ? $0 : nil }) ?? sessions.last { come(id) } else { more() }
    }

    /// Another one, where the last session in use is.
    func more() {
        guard !starting else { return }
        starting = true
        let near = isVisible ? session : c.focused
        let folder = near.flatMap(c.session)?.cwd ?? c.current.flatMap { $0.folder.isEmpty ? nil : $0.folder } ?? NSHomeDirectory()
        func start(_ space: Int) {
            Controller.defaults.set(space, forKey: "quick")
            DispatchQueue.global(qos: .userInitiated).async {
                let r = Service.new(in: folder, agent: .shell, size: nil, place: ["space": space])
                DispatchQueue.main.async { [self] in
                    starting = false
                    guard r.code == 0, let id = Int(r.out) else { return tell("The quick terminal did not start", r.out) }
                    wanted = id
                    renew()
                }
            }
        }
        if let space { return start(space.id) }
        Service.edit("add_space", ["name": Quick.name, "icon": "bolt.fill", "color": "purple", "quick": true]) { [self] in if let id = $0 { start(id) } else { starting = false } }
    }

    func come(_ id: Int) {
        guard c.session(id) != nil else { return }
        if isVisible, session == id { return Controller.test == nil ? makeKeyAndOrderFront(nil) : () }
        let new = !isVisible
        c.free(id)
        if new {
            let s = NSScreen.main?.visibleFrame ?? .zero
            let w = min(max(CGFloat(Controller.defaults.object(forKey: "quickWidth") as? Double ?? 1000), minSize.width), s.width - 40), h = min(max(CGFloat(Controller.defaults.object(forKey: "quickHeight") as? Double ?? 420), minSize.height), s.height - 40)
            setFrame(NSRect(x: s.midX - w / 2, y: s.maxY - h - 6, width: w, height: h), display: false)
        }
        last = id
        light.tone(tint)
        mount(id)
        draw()
        if Controller.test == nil { makeKeyAndOrderFront(nil) } else { orderBack(nil) }
        shown()
        if new { drop() }
        c.quickChanged()
        if new { c.card.changed(moved: true) }
    }

    private var tint: NSColor { space.flatMap { Tint.color($0.color) } ?? Help.lilac }

    /// From behind the menu bar.
    private func drop() {
        guard StateView.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let v = contentView else { return }
        v.wantsLayer = true
        let m = CASpringAnimation(keyPath: "transform.translation.y"), f = CABasicAnimation(keyPath: "opacity")
        (m.fromValue, m.toValue, m.mass, m.stiffness, m.damping) = (v.isFlipped ? -60 : 60, 0, 1, 520, 40)
        m.duration = m.settlingDuration
        (f.fromValue, f.toValue, f.duration) = (0, 1, 0.12)
        v.layer?.add(m, forKey: "drop")
        v.layer?.add(f, forKey: "in")
    }

    func leave() {
        guard isVisible else { return }
        Controller.defaults.set(Double(frame.width), forKey: "quickWidth")
        Controller.defaults.set(Double(frame.height), forKey: "quickHeight")
        orderOut(nil)
        unmount()
        c.quickChanged()
    }

    func renew() {
        // Once it is known to be elsewhere, or it would come back here.
        if let id = kept, !(c.world.layout.space(of: c.world.layout.tab(with: id)?.id)?.isQuick ?? true) {
            kept = nil
            c.present(id)
        }
        if let w = wanted, c.session(w) != nil {
            wanted = nil
            return come(w)
        }
        guard isVisible else { return }
        guard let now = session, sessions.contains(now) else {
            if let next = sessions.last { come(next) } else { leave() }
            return
        }
        draw()
    }

    private var drawn = ""
    private func draw() {
        let all = sessions.compactMap(c.session)
        let key = all.map { "\($0.id)\($0.name)" }.joined(separator: "|") + "/\(session ?? 0)"
        covered(c.isCovered(self))
        guard key != drawn else { return }
        drawn = key
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, s) in (all.map { Optional($0) } + [nil]).enumerated() {
            let b = NSButton(title: s?.name ?? "+", target: self, action: #selector(choose(_:)))
            b.tag = s?.id ?? 0
            b.isBordered = false
            b.refusesFirstResponder = true
            b.wantsLayer = true
            b.font = Help.rounded(12, .semibold)
            b.toolTip = s == nil ? "Another one  ⌘T" : i < 9 ? "⌘\(i + 1)" : nil
            b.setAccessibilityLabel(s?.name ?? "New quick terminal")
            b.widthAnchor.constraint(equalToConstant: min(b.intrinsicContentSize.width + 20, 160)).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            Glass.chip(b, on: s != nil && s?.id == session, tint)
            chips.addArrangedSubview(b)
        }
    }

    @objc private func choose(_ b: NSButton) { b.tag == 0 ? more() : come(b.tag) }

    /// An ordinary tab, in the space that is in use.
    func keep() {
        guard let id = session, let t = c.world.layout.tab(with: id) else { return }
        guard let to = c.current else { return NSSound.beep() }
        leave()
        last = nil
        Service.edit("move", ["id": t.id, "space": to.id]) { [self] _ in
            kept = id
            renew()
        }
    }

    override func command(_ k: String, _ e: NSEvent) {
        switch k {
        case "\r": keep()
        case "t": more()
        case "w": if let session { c.end([session]) }
        case ".": leave()
        default: if let n = Int(k), n > 0, sessions.indices.contains(n - 1) { come(sessions[n - 1]) }
        }
    }

    override func focus(_ on: Bool) {
        super.focus(on)
        c.quickChanged()
        if !on { settle() }
    }

    /// Goes when the person has gone elsewhere: not for a dialog about it, nor
    /// for a card or the small window over it, which give the keyboard back.
    func settle() {
        guard isVisible, Controller.test == nil else { return }
        DispatchQueue.main.async { [self] in if isVisible, !isKeyWindow, attachedSheet == nil, NSApp.modalWindow == nil, !c.card.isKey, !c.peek.isKeyWindow { leave() } }
    }

    override func covered(_ on: Bool) { hint.set("\(c.keys.name(.quick)) away" + (on ? "" : "  ⌘⏎ keep as a tab  ⌘W end"), words: true) }
}

/// Shortcuts that work in every app. macOS gives them out without asking for
/// any permission, and only these reach gmux.
final class Hotkeys {
    enum Which: UInt32, CaseIterable { case card = 1, quick = 2 }
    struct Key: Equatable {
        let name: String, code: Int, mods: Int
        /// The same for a menu.
        var sign: String { code == kVK_Return ? "\r" : code == kVK_Space ? " " : code == kVK_DownArrow ? String(UnicodeScalar(NSDownArrowFunctionKey)!) : name.suffix(1).lowercased() }
        var flags: NSEvent.ModifierFlags { [(controlKey, NSEvent.ModifierFlags.control), (optionKey, .option), (cmdKey, .command)].reduce(into: []) { if mods & $1.0 != 0 { $0.insert($1.1) } } }
    }
    static let choices: [Which: [Key]] = {
        let ca = controlKey | optionKey
        let rest = [Key(name: "⌃⌥⏎", code: kVK_Return, mods: ca), Key(name: "⌥Space", code: kVK_Space, mods: optionKey), Key(name: "⌃⌥Space", code: kVK_Space, mods: ca), Key(name: "⌃⌥⌘T", code: kVK_ANSI_T, mods: ca | cmdKey), Key(name: "⌃⌥⌘A", code: kVK_ANSI_A, mods: ca | cmdKey), Key(name: "⌃⌥↓", code: kVK_DownArrow, mods: ca)]
        return [.card: [Key(name: "⌃⌥A", code: kVK_ANSI_A, mods: ca)] + rest, .quick: [Key(name: "⌃⌥T", code: kVK_ANSI_T, mods: ca)] + rest]
    }()

    var onPress: (Which) -> Void = { _ in }
    private var refs: [Which: EventHotKeyRef] = [:]
    private(set) var taken: Set<UInt32> = []

    func key(_ w: Which) -> Key? {
        let n = Controller.defaults.string(forKey: "hotkey\(w.rawValue)")
        return n == "off" ? nil : Hotkeys.choices[w]!.first { $0.name == n } ?? Hotkeys.choices[w]![0]
    }
    func name(_ w: Which) -> String { key(w)?.name ?? "" }

    func set(_ w: Which, _ k: Key?) {
        Controller.defaults.set(k?.name ?? "off", forKey: "hotkey\(w.rawValue)")
        register()
    }

    func start() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, me in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            if let w = Which(rawValue: id.id), let me { Unmanaged<Hotkeys>.fromOpaque(me).takeUnretainedValue().onPress(w) }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), nil)
        register()
    }

    /// The menus show them, and the help reads the menus.
    var items: [Which: NSMenuItem] = [:] { didSet { label() } }
    private func label() {
        for (w, i) in items {
            i.keyEquivalent = key(w)?.sign ?? ""
            i.keyEquivalentModifierMask = key(w)?.flags ?? []
        }
    }

    /// What macOS sends when one is pressed, for the self-test.
    func pretend(_ w: Which) {
        var e: EventRef?, id = EventHotKeyID(signature: 0x676D7578, id: w.rawValue)
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &e)
        SetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(e, GetApplicationEventTarget())
        ReleaseEvent(e)
    }

    private func register() {
        label()
        // The copy that is tested must not take keys from the one in use.
        guard Controller.test == nil else { return }
        refs.values.forEach { UnregisterEventHotKey($0) }
        (refs, taken) = ([:], [])
        for w in Which.allCases {
            guard let k = key(w) else { continue }
            var r: EventHotKeyRef?
            let s = RegisterEventHotKey(UInt32(k.code), UInt32(k.mods), EventHotKeyID(signature: 0x676D7578, id: w.rawValue), GetApplicationEventTarget(), 0, &r)
            if s == noErr, let r { refs[w] = r } else { taken.insert(w.rawValue) }
        }
    }
}

import AppKit
import GhosttyKit
import UserNotifications

/// A terminal in a window of glass, apart from the main one.
class Frame: NSPanel, NSWindowDelegate {
    private let body = NSView(), fill = NSView()
    private var term: TerminalView?
    var session: Int? { term?.session }
    var onKey: () -> Void = {}

    init(_ r: NSRect, _ style: NSWindow.StyleMask) {
        super.init(contentRect: r, styleMask: style, backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        appearance = NSAppearance(named: .darkAqua)
        delegate = self
    }

    override var canBecomeKey: Bool { true }

    /// The terminal lies in the glass like a picture in its frame.
    func hold(in glass: NSView, top: CGFloat) {
        for v in [fill, body] {
            v.wantsLayer = true
            v.layer?.cornerRadius = 17
            v.layer?.cornerCurve = .continuous
            v.layer?.masksToBounds = true
            v.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(v)
            NSLayoutConstraint.activate([v.topAnchor.constraint(equalTo: glass.topAnchor, constant: top), v.bottomAnchor.constraint(equalTo: glass.bottomAnchor, constant: -9), v.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 9), v.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -9)])
        }
        fill.layer?.borderWidth = 1
        fill.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        recolour()
    }

    func recolour() { fill.layer?.backgroundColor = Ghostty.shared.background.cgColor }

    func mount(_ id: Int) {
        unmount()
        contentView?.layoutSubtreeIfNeeded()
        let t = TerminalView(session: id, scale: backingScaleFactor, size: body.bounds.size)
        t.frame = body.bounds
        t.autoresizingMask = [.width, .height]
        t.onClose = { [weak self, weak t] in if let self, self.term === t { self.lost() } }
        body.addSubview(t)
        term = t
    }

    /// Now that the window is there.
    func shown() {
        guard let term else { return }
        makeFirstResponder(term)
        term.setVisible(true)
        term.windowFocus(isKeyWindow)
    }

    func unmount() {
        term?.removeFromSuperview()
        term?.dispose()
        term = nil
    }

    func lost() { unmount() }
    func windowWillClose(_: Notification) { unmount() }
    func windowDidChangeScreen(_: Notification) { term?.moved() }
    func windowDidBecomeKey(_: Notification) { focus(true) }
    func windowDidResignKey(_: Notification) { focus(false) }
    func focus(_ on: Bool) {
        onKey()
        ghostty_app_set_focus(Ghostty.shared.app, on)
        term?.windowFocus(on)
    }

    func command(_: String, _: NSEvent) {}
    /// A card takes the shortcuts, so they are not offered here.
    func covered(_: Bool) {}
    /// Beyond ⌘ and what digits need on some keyboards.
    var onMore: (NSEvent) -> Void = { _ in }

    /// The menu's shortcuts are about the main window: ⌘W there ends a session.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
        switch e.charactersIgnoringModifiers {
        case "c": NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case "v": NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case let k:
            // ⌥⌘⏎ is not ⌘⏎, and ⇧⌘W not ⌘W.
            let more = e.modifierFlags.intersection([.option, .control, .shift])
            if more.isEmpty || (more == .shift && Int(k ?? "") != nil) { command(k ?? "", e) } else { onMore(e) }
        }
        return true
    }
}

/// The real terminal of a session that waits, over whatever is on the screen.
/// Its question is answered with its own keys, so nothing has to be guessed.
final class Peek: Frame {
    private let state = StateView(), what = NSTextField(labelWithString: ""), hint = KeyCaps(), light = About.Light()
    var tint: () -> NSColor = { Help.lilac }
    private var asked = false, leaving = false
    var onGo: (Int) -> Void = { _ in }

    init() {
        super.init(NSRect(x: 0, y: 0, width: 820, height: 480), [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel])
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        level = .floating
        minSize = NSSize(width: 480, height: 260)
        let glass = NSView()
        contentView = Glass.view(glass, NSSize(width: 820, height: 480), radius: 26, light: light)
        what.font = Help.rounded(13, .bold)
        what.textColor = .white
        what.lineBreakMode = .byTruncatingTail
        what.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        covered(false)
        hold(in: glass, top: 40)
        for v in [state, what, hint] {
            v.translatesAutoresizingMaskIntoConstraints = false
            glass.addSubview(v)
        }
        NSLayoutConstraint.activate([
            state.leadingAnchor.constraint(equalTo: glass.leadingAnchor, constant: 84), state.centerYAnchor.constraint(equalTo: glass.topAnchor, constant: 20),
            state.widthAnchor.constraint(equalToConstant: 16), state.heightAnchor.constraint(equalToConstant: 16),
            what.leadingAnchor.constraint(equalTo: state.trailingAnchor, constant: 8), what.centerYAnchor.constraint(equalTo: state.centerYAnchor),
            hint.leadingAnchor.constraint(greaterThanOrEqualTo: what.trailingAnchor, constant: 12), hint.trailingAnchor.constraint(equalTo: glass.trailingAnchor, constant: -16), hint.centerYAnchor.constraint(equalTo: state.centerYAnchor),
        ])
        center()
        if Controller.test == nil { setFrameAutosaveName("peek") }
    }

    func show(_ s: Session, _ look: StateView.Look) {
        let new = !isVisible
        light.tone(tint())
        mount(s.id)
        asked = s.doing.blocked
        leaving = false
        update(s, look)
        if Controller.test == nil { makeKeyAndOrderFront(nil) } else { orderBack(nil) }
        if new { Glass.pop(contentView) }
        shown()
    }

    override func lost() { close() }
    override func covered(_ on: Bool) { hint.isHidden = on; hint.set("⌘⏎ go there ⌘W close", words: true) }
    var onClosed: () -> Void = {}
    override func windowWillClose(_ n: Notification) {
        super.windowWillClose(n)
        onClosed()
    }
    override func focus(_ on: Bool) {
        super.focus(on)
        onFocus()
    }
    var onFocus: () -> Void = {}

    /// Once the question is answered there is nothing more to see here.
    func update(_ s: Session?, _ look: StateView.Look) {
        guard session != nil else { return }
        guard let s else { return close() }
        state.set(look)
        what.stringValue = "\(s.name)  ·  \(s.detail)"
        if s.doing.blocked { (asked, leaving) = (true, false) } else if asked, !leaving {
            leaving = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in if let self, self.leaving { self.close() } }
        }
    }

    override func command(_ k: String, _: NSEvent) {
        switch k {
        case "\r": if let id = session {
            close()
            onGo(id)
        }
        case "w", ".": close()
        default: break
        }
    }
}

/// Mac notifications while gmux is not in front.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// What was told of each session: its state and since when.
    private var told: [Int: String]?
    /// May show it in another way; if it does not, it calls back.
    var first: (_ s: Session, _ away: Bool, _ other: @escaping () -> Void) -> Void = { $2() }
    /// What may be said of it where anybody looks.
    var tame: (Session) -> Session = { $0 }
    var onOpen: (Int) -> Void = { _ in }, onAnswer: (Int) -> Void = { _ in }
    private var center: UNUserNotificationCenter? { Controller.test == nil && Bundle.main.bundleIdentifier != nil ? .current() : nil }

    func start() {
        center?.delegate = self
        let answer = UNNotificationAction(identifier: "answer", title: "Answer Here")
        center?.setNotificationCategories([UNNotificationCategory(identifier: "blocked", actions: [answer], intentIdentifiers: [])])
    }

    /// `waiting` without what the person has in view; returns what is new.
    @discardableResult
    func update(_ waiting: [Session], on: Bool, away: @escaping () -> Bool, still: @escaping (Int) -> Session?) -> [Int] {
        let now = Dictionary(waiting.map { ($0.id, "\($0.words) \($0.since ?? 0)") }) { a, _ in a }
        let was = told
        told = now
        // What waited before the app started is in the sidebar.
        guard let was else { return [] }
        let over = was.keys.filter { now[$0] == nil }.map(String.init)
        if !over.isEmpty { center?.removeDeliveredNotifications(withIdentifiers: over) }
        guard on else { return [] }
        let new = waiting.filter { was[$0.id] != now[$0.id] }.map(\.id)
        if !new.isEmpty {
            // Many states pass by themselves within a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                for id in new { if let s = still(id), s.attention { first(s, away()) { if away() { self.post(s) } } } }
            }
        }
        return new
    }

    private func post(_ s: Session) {
        guard let center else { return }
        let s = tame(s)
        let c = UNMutableNotificationContent()
        c.title = "\(s.name) \(s.words)"
        c.body = (s.message ?? "").isEmpty ? s.hidden ?? false ? s.detail : s.kind.title + " · " + (s.title.isEmpty ? s.folder : s.title) : s.message!
        c.userInfo = ["session": s.id]
        if s.doing.blocked || s.talks { c.categoryIdentifier = "blocked" }
        if s.doing.blocked || s.wonders { c.sound = .default }
        // Asks the person the first time there is something to say.
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            if ok { center.add(UNNotificationRequest(identifier: String(s.id), content: c, trigger: nil)) }
        }
    }

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if let id = r.notification.request.content.userInfo["session"] as? Int {
            DispatchQueue.main.async { r.actionIdentifier == "answer" ? self.onAnswer(id) : self.onOpen(id) }
        }
        done()
    }
}

/// Looks for text in one terminal; Ghostty does the looking.
final class SearchBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private(set) weak var term: TerminalView?
    private var total = 0, at = 0
    var shown: String { count.stringValue }

    init() {
        super.init(frame: .zero)
        let glass = NSGlassEffectView()
        glass.cornerRadius = 17
        glass.tintColor = NSColor(srgbRed: 0.08, green: 0.06, blue: 0.18, alpha: 0.72)
        field.placeholderString = "Find"
        field.delegate = self
        field.focusRingType = .none
        // The glass is its box.
        field.isBezeled = false
        field.drawsBackground = false
        field.textColor = .white
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        count.textColor = Glass.soft
        count.alignment = .right
        for v in [glass, field, count] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor), glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), field.centerYAnchor.constraint(equalTo: centerYAnchor), field.trailingAnchor.constraint(equalTo: count.leadingAnchor, constant: -8),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), count.centerYAnchor.constraint(equalTo: centerYAnchor), count.widthAnchor.constraint(equalToConstant: 62),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func open(_ t: TerminalView, _ text: String? = nil) {
        if term !== t { term?.act("end_search") }
        term = t
        if isHidden { Glass.pop(self) }
        isHidden = false
        if let text { field.stringValue = text }
        window?.makeFirstResponder(field)
        look()
    }

    func close() {
        guard !isHidden else { return }
        isHidden = true
        term?.act("end_search")
        if let term { window?.makeFirstResponder(term) }
        term = nil
    }

    func step(_ back: Bool) { term?.act(back ? "navigate_search:previous" : "navigate_search:next") }

    func found(total t: Int?, at a: Int?) {
        if let t { total = max(t, 0) }
        if let a { at = a + 1 }
        count.stringValue = field.stringValue.isEmpty ? "" : total == 0 ? "none" : at > 0 ? "\(at) of \(total)" : "\(total)"
    }

    private func look() {
        (total, at) = (0, 0)
        term?.act("search:" + field.stringValue)
        found(total: nil, at: nil)
    }

    func controlTextDidChange(_: Notification) { look() }

    func control(_: NSControl, textView _: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)): step(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}

/// Something went wrong and was worked around.
final class Notice: NSView {
    private let text = NSTextField(wrappingLabelWithString: ""), close = NSButton()
    private var none: NSLayoutConstraint!
    private let onClick: (() -> Void)?, onClose: () -> Void

    init(_ color: NSColor = .systemRed, onClick: (() -> Void)? = nil, onClose: @escaping () -> Void = { Service.change(["dismiss"]) }) {
        (self.onClick, self.onClose) = (onClick, onClose)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.borderColor = color.withAlphaComponent(0.5).cgColor
        layer?.backgroundColor = color.withAlphaComponent(0.25).cgColor
        text.font = .systemFont(ofSize: 11)
        text.maximumNumberOfLines = 9
        text.isSelectable = false
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        close.target = self
        close.action = #selector(dismiss)
        for v in [text, close] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        none = heightAnchor.constraint(equalToConstant: 0)
        let bottom = text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            none, bottom, text.topAnchor.constraint(equalTo: topAnchor, constant: 8), text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), text.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), close.topAnchor.constraint(equalTo: topAnchor, constant: 8), close.widthAnchor.constraint(equalToConstant: 14),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ problems: [String]) {
        let t = problems.joined(separator: "\n\n")
        guard text.stringValue != t else { return }
        text.stringValue = t
        toolTip = t
        isHidden = t.isEmpty
        none.isActive = t.isEmpty
    }

    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onClick?() } }
    override func mouseDown(with _: NSEvent) {}
    @objc private func dismiss() { onClose() }
}

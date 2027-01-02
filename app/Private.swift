import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI

/// Private tabs. That a tab is one is kept in the layout; which one is open is
/// only known here, and only until something else is looked at. It is against
/// eyes, not against programs: the command line still reads every session.
extension Controller {
    func isPrivate(_ session: Int) -> Bool { raw.layout.tab(with: session)?.private ?? false }
    func isLocked(_ t: Item?) -> Bool { t.map { $0.private ?? false && $0.id != opened } ?? false }

    /// What the rest of the app gets to know: of a locked tab not what its
    /// sessions are about. So no list, sign or title has to think of it.
    func veiled(_ w: World) -> World {
        let ids = Set(w.layout.spaces.flatMap(\.tabs).filter(isLocked).flatMap(\.sessions))
        guard !ids.isEmpty else { return w }
        var w = w
        for i in w.sessions.indices where ids.contains(w.sessions[i].id) { w.sessions[i] = w.sessions[i].veiled }
        return w
    }

    /// ⌘L: locks this tab, which makes it a private one, or opens it.
    @objc func lockTab() {
        guard !stray(), let t = tab else { return }
        if isLocked(t) { stage.veil.ask() } else if t.private ?? false { lock() } else {
            guard raw.layout.item(t.id)?.private != nil else { return tell("Not yet", "The background service is still the one from before the update. Restart it from the menu bar first.") }
            Service.edit("set", ["id": t.id, "private": true])
        }
    }

    func unhide(_ t: Item) { if !isLocked(t) { Service.edit("set", ["id": t.id, "private": false]) } }

    /// Whatever was open is not any more.
    func lock() {
        guard opened != nil else { return }
        opened = nil
        world = veiled(raw)
        relook()
    }

    /// The person has shown who they are, for the tab that was in view then.
    func unlocked(_ id: Int) {
        guard tab?.id == id, window.isVisible, !window.isMiniaturized else { return }
        opened = id
        world = veiled(raw)
        relook()
    }

    func setUpPrivate() {
        stage.isLocked = { [weak self] in self?.isLocked($0) ?? true }
        stage.veil.onOpen = { [weak self] in self?.unlocked($0) }
        let lock = { [weak self] (_: Notification) in self?.lock() ?? () }
        let mac = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { mac.addObserver(forName: n, object: nil, queue: .main, using: lock) }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main, using: lock)
        for n in [NSApplication.didHideNotification, NSWindow.didMiniaturizeNotification] { NotificationCenter.default.addObserver(forName: n, object: n == NSApplication.didHideNotification ? nil : window, queue: .main, using: lock) }
    }

    func privateCommands(_ t: Item) -> [Command] {
        if isLocked(t) { return t.id == tab?.id ? [Command("lock.open", "Unlock This Tab…", "⌘L", also: "private secure touch id password show") { self.lockTab() }] : [] }
        if t.private ?? false {
            return (t.id == tab?.id ? [Command("lock", "Lock This Tab Now", "⌘L", also: "private secure hide blur") { self.lockTab() }] : [])
                + [Command("lock.slash", "No Longer Private", also: "unlock secure tab public show") { self.unhide(t) }]
        }
        return t.id == tab?.id ? [Command("lock", "Make Tab Private", "⌘L", also: "lock secure hide blur touch id") { self.lockTab() }] : []
    }
}

extension Session {
    /// Without anything that says what it is about.
    var veiled: Session {
        var s = self
        (s.title, s.branch, s.changes, s.hidden, s.purpose) = ("", nil, nil, true, nil)
        if !(unlock ?? "").isEmpty { s.unlock = Session.secretly }
        // That much is about gmux, not about the work.
        if message != Session.interrupted { s.message = "" }
        return s
    }
}

/// Over a tab that is locked: that there is something can be seen, not what.
final class Veil: NSVisualEffectView {
    private let title = NSTextField(labelWithString: "This tab is private"), hint = NSTextField(labelWithString: ""), sign = NSImageView(), slot = NSView(), light = About.Light()
    private lazy var button = NSButton(title: "Unlock…", target: self, action: #selector(ask))
    private var card: NSView!
    private var finger: NSView?, listening: LAContext?, asking: LAContext?
    private(set) var tab: Int?
    var listens: Bool { listening != nil }
    var room: NSSize { finger?.frame.size ?? .zero }
    var onOpen: (Int) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        material = .fullScreenUI
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        let shade = NSView()
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.04, blue: 0.11, alpha: 0.22).cgColor
        shade.autoresizingMask = [.width, .height]
        addSubview(shade)
        title.font = Help.rounded(19, .bold)
        title.textColor = .white
        hint.font = .systemFont(ofSize: 12.5)
        hint.textColor = Glass.soft
        sign.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 34, weight: .semibold))
        sign.contentTintColor = .white
        button.isBordered = false
        button.wantsLayer = true
        button.font = Help.rounded(12.5, .semibold)
        button.refusesFirstResponder = true
        Glass.chip(button, on: true, Help.lilac)
        slot.addSubview(sign)
        let all = NSStackView(views: [slot, title, hint, button])
        all.orientation = .vertical
        all.spacing = 7
        all.setCustomSpacing(14, after: slot)
        all.setCustomSpacing(16, after: hint)
        let body = NSView()
        for v in [all, sign] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        body.addSubview(all)
        card = Glass.view(body, NSSize(width: 320, height: 236), radius: 26, light: light)
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: 64), slot.heightAnchor.constraint(equalToConstant: 64), sign.centerXAnchor.constraint(equalTo: slot.centerXAnchor), sign.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 132), button.heightAnchor.constraint(equalToConstant: 28),
            all.centerXAnchor.constraint(equalTo: body.centerXAnchor), all.centerYAnchor.constraint(equalTo: body.centerYAnchor),
            card.centerXAnchor.constraint(equalTo: centerXAnchor), card.centerYAnchor.constraint(equalTo: centerYAnchor), card.widthAnchor.constraint(equalToConstant: 320), card.heightAnchor.constraint(equalToConstant: 236),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("This tab is private and locked")
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    // What is below is not for the mouse either.
    override func hitTest(_ p: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(p) ?? (frame.contains(p) ? self : nil) }
    override func mouseDown(with _: NSEvent) { window?.makeFirstResponder(self) }
    override func rightMouseDown(with _: NSEvent) {}
    override func scrollWheel(with _: NSEvent) {}
    override func keyDown(with e: NSEvent) { if [36, 49, 76].contains(e.keyCode) { ask() } else { NSSound.beep() } }

    func cover(_ id: Int, tint: NSColor) {
        if tab != id { stop(); asking?.invalidate(); asking = nil }
        tab = id
        light.tone(tint)
        isHidden = false
        listen()
    }

    func uncover() {
        guard tab != nil || !isHidden else { return }
        tab = nil
        stop()
        asking?.invalidate()
        asking = nil
        isHidden = true
    }

    /// With Touch ID a finger is enough, without any dialog: its sign is part
    /// of the glass. Only while the window has the keyboard.
    func listen() {
        guard let tab, listening == nil, asking == nil else { return }
        let c = LAContext()
        guard Controller.test == "touch" || Controller.test == nil && window?.isKeyWindow ?? false, c.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return say(false) }
        let v = LAAuthenticationView(context: c, controlSize: .regular)
        v.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(v)
        NSLayoutConstraint.activate([v.centerXAnchor.constraint(equalTo: slot.centerXAnchor), v.centerYAnchor.constraint(equalTo: slot.centerYAnchor)])
        (finger, listening) = (v, c)
        say(true)
        c.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "show a private tab") { ok, _ in
            DispatchQueue.main.async { [weak self] in
                if Controller.test != nil { print("touch ended", ok) }
                // Another one, or none, by now: that answer is for nobody.
                guard let self, self.listening === c, self.tab == tab else { return }
                self.stop()
                if ok { self.onOpen(tab) } else { self.say(false) }
            }
        }
    }

    func stop() {
        listening?.invalidate()
        finger?.removeFromSuperview()
        (listening, finger) = (nil, nil)
        say(false)
    }

    private func say(_ touch: Bool) {
        sign.isHidden = touch
        hint.stringValue = touch ? "Touch the sensor to see it" : "Only you can open it"
        button.title = touch ? "Use Password…" : "Unlock…"
    }

    /// The dialog of macOS: Touch ID, or the password of the Mac.
    @objc func ask() {
        guard let tab, asking == nil, Controller.test == nil else { return }
        stop()
        let c = LAContext()
        asking = c
        c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "show a private tab") { ok, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.asking === c else { return }
                self.asking = nil
                if ok, self.tab == tab { self.onOpen(tab) } else { self.listen() }
            }
        }
    }

    /// The badge of a session in a private tab.
    static func mark(_ i: NSImage?, open: Bool) -> NSImage? {
        guard let i, let lock = NSImage(systemSymbolName: open ? "lock.open.fill" : "lock.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: i.size.width * 0.34, weight: .bold).applying(.init(paletteColors: [.white]))) else { return i }
        return NSImage(size: i.size, flipped: false) { r in
            i.draw(in: r, from: .zero, operation: .sourceOver, fraction: open ? 1 : 0.55)
            let z = r.width * 0.56, at = NSRect(x: r.maxX - z, y: 0, width: z, height: z)
            NSColor(srgbRed: 0.12, green: 0.09, blue: 0.24, alpha: 0.95).setFill()
            NSBezierPath(ovalIn: at).fill()
            lock.draw(in: NSRect(x: at.midX - lock.size.width / 2, y: at.midY - lock.size.height / 2, width: lock.size.width, height: lock.size.height))
            return true
        }
    }
}

import AppKit

/// What an agent asks, as the service reads it from its screen (`ask.rs`).
struct Ask: Decodable, Equatable {
    struct Choice: Decodable, Equatable {
        let label, note: String
        /// It wants words after it.
        let text: Bool
    }
    let id, kind, about, what, why, question: String
    let choices: [Choice]
    /// Its last words, and not a prompt: whatever is answered is typed.
    var talk: Bool { ["asks", "said"].contains(kind) }

    /// From `said.rs`.
    static func said(_ v: [String: Any]) -> Ask? {
        guard let id = v["id"] as? String, let text = v["text"] as? String else { return nil }
        return Ask(id: id, kind: v["asks"] as? Bool ?? false ? "asks" : "said", about: "", what: text, why: "", question: "", choices: [])
    }

    var words: String {
        switch kind {
        case "command": "wants to run a command"
        case "change": "wants to change " + ((about as NSString).lastPathComponent)
        case "question": "has a question"
        case "plan": "has a plan ready"
        case "asks": "asks you something"
        case "said": "is finished"
        default: "asks for permission"
        }
    }
}

/// The question of an agent that waits, on glass over whatever is on the
/// screen, to be answered with a click or a digit. It comes without taking the
/// keyboard. What cannot be shown whole is for the terminal, see `Peek`.
final class Card: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    private final class Panel: NSPanel {
        var onKey: (NSEvent) -> Bool = { _ in false }
        override var canBecomeKey: Bool { true }
        override func keyDown(with e: NSEvent) { if !onKey(e) { NSSound.beep() } }
        // Whatever was clicked last, keys are for the answers, unless words are written.
        override func sendEvent(_ e: NSEvent) {
            if e.type == .keyDown, !e.modifierFlags.contains(.command), (firstResponder as? NSTextView)?.isEditable != true { return keyDown(with: e) }
            super.sendEvent(e)
        }
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            guard e.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: e) }
            let edit: [String: Selector] = ["a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:))]
            if let s = edit[e.charactersIgnoringModifiers ?? ""] { NSApp.sendAction(s, to: nil, from: self) } else { _ = onKey(e) }
            return true
        }
    }

    /// One answer: its digit, what it says, and more about it.
    private final class Row: NSView {
        /// For the one with a shortcut, while that would go elsewhere.
        func pale(_ on: Bool) { if wide { cap.alphaValue = on ? 0.55 : 1 } }
        private var wide = false
        private let cap = KeyCaps(), label = NSTextField(wrappingLabelWithString: ""), note = NSTextField(wrappingLabelWithString: "")
        var onPress: () -> Void = {}
        var tint = Help.lilac
        private let first: Bool
        private var over = false { didSet { paint() } }

        init(_ n: Int, _ c: Ask.Choice, _ tint: NSColor, _ key: String? = nil) {
            first = n == 1
            self.tint = tint
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 13
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            cap.set(key ?? String(n))
            wide = key != nil
            label.stringValue = c.label
            label.font = Help.rounded(13.5, .semibold)
            label.textColor = .white
            note.stringValue = c.note
            note.font = .systemFont(ofSize: 12)
            note.textColor = Glass.soft
            for t in [label, note] {
                t.maximumNumberOfLines = 3
                t.isSelectable = false
                t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            let words = NSStackView(views: c.note.isEmpty ? [label] : [label, note])
            words.orientation = .vertical
            words.alignment = .leading
            words.spacing = 1
            for v in [cap, words] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                addSubview(v)
            }
            NSLayoutConstraint.activate([
                cap.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11), cap.topAnchor.constraint(equalTo: topAnchor, constant: 9),
                words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: key == nil ? 40 : 58), words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                words.topAnchor.constraint(equalTo: topAnchor, constant: 9), words.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(c.label + (c.note.isEmpty ? "" : ", " + c.note))
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            paint()
        }

        required init?(coder: NSCoder) { fatalError() }

        private func paint() {
            layer?.backgroundColor = (first ? tint.withAlphaComponent(over ? 0.62 : 0.44) : NSColor.white.withAlphaComponent(over ? 0.17 : 0.07)).cgColor
            layer?.borderColor = (first ? tint.withAlphaComponent(0.85) : NSColor.white.withAlphaComponent(0.13)).cgColor
        }

        override func mouseEntered(with _: NSEvent) { over = true }
        override func mouseExited(with _: NSEvent) { over = false }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onPress() } }
        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }
        override func hitTest(_ p: NSPoint) -> NSView? { superview.map { bounds.contains(convert(p, from: $0)) } ?? false ? self : nil }
    }

    /// What else can be done, as its key and a word; a click does the same.
    private final class Link: NSView {
        private let cap = KeyCaps()
        let onPress: () -> Void
        init(_ t: String, pale: Bool = false, _ f: @escaping () -> Void) {
            onPress = f
            super.init(frame: .zero)
            cap.set(t, words: true)
            if pale { cap.alphaValue = 0.55 }
            cap.translatesAutoresizingMaskIntoConstraints = false
            addSubview(cap)
            NSLayoutConstraint.activate([cap.leadingAnchor.constraint(equalTo: leadingAnchor), cap.trailingAnchor.constraint(equalTo: trailingAnchor), cap.topAnchor.constraint(equalTo: topAnchor), cap.bottomAnchor.constraint(equalTo: bottomAnchor)])
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
            setAccessibilityLabel(t)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func mouseDown(with _: NSEvent) {}
        override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onPress() } }
        override func accessibilityPerformPress() -> Bool {
            onPress()
            return true
        }
        override func hitTest(_ p: NSPoint) -> NSView? { superview.map { bounds.contains(convert(p, from: $0)) } ?? false ? self : nil }
    }

    private unowned let c: Controller
    private let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
    private let light = About.Light(), badge = NSImageView(), name = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: ""), more = NSTextField(labelWithString: "")
    private let scroll = NSScrollView(), text = NSTextView(), why = NSTextField(wrappingLabelWithString: ""), question = NSTextField(wrappingLabelWithString: "")
    private let rows = NSStackView(), field = NSTextField(), pit = NSView(), hint = KeyCaps(), links = NSStackView(), all = NSStackView(), box = NSView()
    private var high: NSLayoutConstraint!, deep: NSLayoutConstraint!
    private(set) var session: Int?
    private(set) var ask: Ask?
    /// The answer that waits for words.
    private var choice: Int?
    private var since = 0.0, sent = false, timer: Timer?
    /// Asks that were put away, by session: they do not come back by themselves.
    private var away: [Int: String] = [:]
    /// The same for last words, until it works again.
    private var left: [Int: String] = [:]
    private var turn = 0
    /// When it appeared, over whatever; `since` is about what it shows.
    private var came = 0.0, took: UInt16?
    /// It has the keyboard, and who had it before.
    private(set) var holds = false
    private weak var before: NSWindow?
    private var lost: (window: NSWindow, at: Double)?
    var isVisible: Bool { panel.isVisible }
    var isKey: Bool { holds }
    var number: Int { panel.windowNumber }
    var words: [String] { ask.map { [name.stringValue, $0.words, $0.what, $0.question] + $0.choices.map(\.label) } ?? [] }

    init(_ c: Controller) {
        self.c = c
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        panel.onKey = { [weak self] in self?.key($0) ?? false }
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: nil) { [weak self] n in
            guard let self, let w = n.object as? NSWindow, w !== self.panel else { return }
            self.lost = (w, CACurrentMediaTime())
        }

        name.font = Help.rounded(16, .bold)
        name.textColor = .white
        sub.font = .systemFont(ofSize: 12.5)
        sub.textColor = Glass.soft
        for t in [name, sub] {
            t.lineBreakMode = .byTruncatingTail
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        more.font = Help.rounded(12, .semibold)
        more.textColor = Glass.soft
        let title = NSStackView(views: [name, sub])
        title.orientation = .vertical
        title.alignment = .leading
        title.spacing = 0
        let top = NSStackView(views: [badge, title, more])
        top.spacing = 11
        top.setHuggingPriority(.defaultHigh, for: .vertical)
        title.setHuggingPriority(.init(1), for: .horizontal)
        top.distribution = .fill
        badge.widthAnchor.constraint(equalToConstant: 34).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 34).isActive = true
        more.setContentHuggingPriority(.required, for: .horizontal)

        box.wantsLayer = true
        box.layer?.cornerRadius = 14
        box.layer?.cornerCurve = .continuous
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        box.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.03, blue: 0.09, alpha: 0.62).cgColor
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 8, height: 10)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        high = box.heightAnchor.constraint(equalToConstant: 40)
        why.font = .systemFont(ofSize: 12.5)
        why.textColor = Glass.soft
        why.maximumNumberOfLines = 4
        question.font = Help.rounded(15, .semibold)
        question.textColor = .white
        for t in [why, question] {
            t.isSelectable = false
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        rows.orientation = .vertical
        rows.spacing = 6
        field.font = Help.rounded(14, .medium)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.maximumNumberOfLines = 0
        pit.wantsLayer = true
        pit.layer?.cornerRadius = 13
        pit.layer?.cornerCurve = .continuous
        pit.layer?.borderWidth = 1
        pit.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        pit.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.03, blue: 0.09, alpha: 0.5).cgColor
        field.translatesAutoresizingMaskIntoConstraints = false
        pit.addSubview(field)
        deep = pit.heightAnchor.constraint(equalToConstant: 40)
        NSLayoutConstraint.activate([deep, field.leadingAnchor.constraint(equalTo: pit.leadingAnchor, constant: 11), field.trailingAnchor.constraint(equalTo: pit.trailingAnchor, constant: -11), field.topAnchor.constraint(equalTo: pit.topAnchor, constant: 11), field.bottomAnchor.constraint(equalTo: pit.bottomAnchor, constant: -10)])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.detachesHiddenViews = true
        let body = NSView()
        for v in [top, box, why, question, rows, pit] as [NSView] {
            all.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        }
        links.spacing = 13
        for v in [all, hint, links] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            high, scroll.topAnchor.constraint(equalTo: box.topAnchor), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            all.topAnchor.constraint(equalTo: body.topAnchor, constant: 15), all.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16), all.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
            hint.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 17), hint.topAnchor.constraint(equalTo: all.bottomAnchor, constant: 13),
            links.leadingAnchor.constraint(equalTo: hint.leadingAnchor), links.topAnchor.constraint(equalTo: hint.topAnchor),
            body.widthAnchor.constraint(equalToConstant: Card.width),
        ])
        panel.contentView = Glass.view(body, NSSize(width: Card.width, height: 200), radius: 26, light: light)
        self.body = body
    }

    private static let width: CGFloat = 500
    private var body: NSView!

    // MARK: coming and going

    /// By itself: not while it shows another, and not what was put away.
    func offer(_ s: Session, else other: @escaping () -> Void) {
        // It comes after this one; or is told of now, if it has no card.
        guard !panel.isVisible else {
            count()
            return fetch(s.id, tries: 6, always: true) { if $0 == nil { other() } }
        }
        // Whatever comes and goes meanwhile: nobody who waits is forgotten.
        fetch(s.id, tries: 6, always: true) { [weak self] a in
            guard let self else { return }
            guard let a else { return other() }
            guard a.kind != "said", !self.c.inView(s.id), let now = self.c.session(s.id), self.c.calls(now) else { return }
            if self.panel.isVisible { return self.count() }
            if !self.putAway(s.id, a) { self.show(s.id, a, keys: false) }
        }
    }

    /// Wanted by the person: with the keyboard; its terminal if there is no other way.
    func open(_ id: Int) {
        (away[id], left[id]) = (nil, nil)
        // What is being written stays; the one wanted comes after it.
        if panel.isVisible, dirty, session != id { return take() }
        fetch(id, tries: 2) { [weak self] a in
            guard let self else { return }
            if let a { self.show(id, a, keys: true) } else {
                self.close()
                // Gone to in the meantime, it needs no window.
                if !self.c.isSeen(id) { self.c.look(into: id) }
            }
        }
    }

    /// The system-wide shortcut: the keyboard to it, or away again.
    func call() {
        // What was there to be read may be answered at once.
        if panel.isVisible { return holds ? putAway() : take() }
        if let s = c.asking() ?? c.calling().first { return c.answer(s.id) }
        nobody()
    }

    func nobody() {
        let all = c.world.sessions, here = all.first { $0.doing.blocked && c.isSeen($0.id) }
        if let here { return note.show("“\(here.name)” asks right here", "Its question is in the window in front", c.tint) }
        guard c.connected else { return note.show("gmux has no connection", "", c.tint) }
        let kinds: [(String, [Doing])] = [("working", [.working]), ("finished", [.done, .error]), ("idle", [.idle])]
        let parts: [String] = kinds.compactMap { name, of in
            let n = all.filter { of.contains($0.doing) }.count
            return n > 0 ? "\(n) \(name)" : nil
        }
        note.show("Nobody needs an answer", parts.joined(separator: "  ·  "), c.tint)
    }

    private(set) lazy var note = Note()
    private func take() {
        if Controller.test == nil { panel.makeKey() }
        if ask?.talk ?? false { panel.makeFirstResponder(field) }
    }

    func putAway() {
        leave()
        close()
    }

    /// Not again by itself.
    private func leave() {
        guard let session, let ask else { return }
        if ask.talk { left[session] = ask.id } else { away[session] = ask.id }
    }
    private func putAway(_ id: Int, _ a: Ask) -> Bool { (a.talk ? left : away)[id] == a.id }

    /// Words that were not sent yet. Nothing takes them from under the fingers.
    private var dirty: Bool { !pit.isHidden && !sent && !field.stringValue.isEmpty }

    /// They went where it can be read anyway.
    func arrived(_ ids: [Int]) {
        if panel.isVisible, let session, ids.contains(session), !dirty, !holds { next() }
    }

    /// The keyboard goes back to where it was, unless it goes on elsewhere.
    func close(back: Bool = true) {
        turn += 1
        timer?.invalidate()
        timer = nil
        let to = back && holds ? before : nil
        panel.orderOut(nil)
        (session, ask, choice, holds, before) = (nil, nil, nil, false, nil)
        field.stringValue = ""
        c.covered()
        if let to { c.give(keyboard: to) }
    }

    /// Something changed: another question, or it was answered in its terminal.
    func update() {
        // Asked anew later, the same is news again.
        away = away.filter { c.session($0.key)?.doing.blocked ?? false }
        left = left.filter { c.session($0.key).map { $0.doing != .working } ?? false }
        guard panel.isVisible, let id = session else { return }
        guard let s = c.session(id), s.doing.blocked || (ask?.talk ?? false && s.talks), !c.isPrivate(id) else {
            if dirty, c.session(id) != nil, !c.isPrivate(id) { return tell("It has gone on. Your words stay here until esc") }
            return next()
        }
        count()
        renew()
    }

    private func renew() {
        guard let id = session, !sent else { return }
        fetch(id, tries: 1) { [weak self] a in
            guard let self, self.session == id, !self.sent, let a, a.id != self.ask?.id else { return }
            if self.dirty { return self.tell("It asks something else by now. esc shows it") }
            self.show(id, a, keys: self.holds)
        }
    }

    /// The one after this, of those that wait.
    private func next(skip: Bool = false) {
        let keys = holds
        if skip { leave() }
        field.stringValue = ""
        let list = c.calling().filter { $0.id != session }
        func look(_ i: Int) {
            guard list.indices.contains(i) else { return close() }
            fetch(list[i].id, tries: 1) { [weak self] a in
                guard let self else { return }
                if let a, a.kind != "said", !self.putAway(list[i].id, a) { self.show(list[i].id, a, keys: keys) } else { look(i + 1) }
            }
        }
        look(0)
    }

    private func fetch(_ id: Int, tries: Int, always: Bool = false, _ done: @escaping (Ask?) -> Void) {
        // It comes over everything, for whoever looks.
        guard !c.isPrivate(id) else { return done(nil) }
        let n = turn, talk = !(c.session(id)?.doing.blocked ?? true)
        Service.ask(["do": talk ? "said" : "ask", "session": String(id)]) { [weak self] r in
            guard let self, always || self.turn == n else { return }
            if talk, let a = (r?["value"] as? [String: Any]).flatMap(Ask.said) { return done(a) }
            if !talk, let v = r?["value"], !(v is NSNull), let d = try? JSONSerialization.data(withJSONObject: v), let a = try? JSONDecoder().decode(Ask.self, from: d) { return done(a) }
            // It says that it waits a moment before it draws what for.
            guard tries > 1, let s = self.c.session(id), s.doing.blocked || s.wonders else { return done(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { if always || self.turn == n { self.fetch(id, tries: tries - 1, always: always, done) } }
        }
    }

    // MARK: what it shows

    private func show(_ id: Int, _ a: Ask, keys: Bool) {
        guard let s = c.session(id), !c.isPrivate(id) else { return }
        note.away()
        let new = !panel.isVisible, tint = c.world.layout.space(of: c.world.layout.tab(with: id)?.id).flatMap { Tint.color($0.color) } ?? c.tint
        (session, ask, choice, sent) = (id, a, nil, false)
        turn += 1
        light.tone(tint)
        badge.image = s.kind.badge(34)
        name.stringValue = s.name
        sub.stringValue = "\(s.kind.title) \(a.words)  ·  \(s.folder)"
        sub.toolTip = a.about.isEmpty ? nil : a.about
        count()
        fill(a)
        why.stringValue = a.why
        why.isHidden = a.why.isEmpty
        // "Do you want to proceed?" is what the answers say too.
        question.stringValue = a.question
        question.isHidden = !["question", "other"].contains(a.kind)
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        field.stringValue = ""
        if a.kind == "asks", Card.yes(a.what) {
            let r = Row(1, Ask.Choice(label: Card.go, note: "", text: false), tint, "⌘Y")
            r.onPress = { [weak self] in self?.agree() }
            rows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        for (i, x) in a.choices.enumerated() {
            let r = Row(i + 1, x, tint)
            r.onPress = { [weak self] in self?.choose(i) }
            rows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        rows.isHidden = rows.arrangedSubviews.isEmpty
        pit.isHidden = !a.talk
        fit()
        tell()
        place(new)
        // Whoever clicks or types right now meant what was there before.
        since = CACurrentMediaTime()
        rows.alphaValue = 0.55
        NSAnimationContext.runAnimationGroup { $0.duration = Card.guardTime; self.rows.animator().alphaValue = 1 }
        if new {
            came = CACurrentMediaTime()
            if Controller.test == nil {
                keys ? panel.makeKeyAndOrderFront(nil) : panel.orderFrontRegardless()
                if !keys, !c.inFront, c.world.layout.on("notify") { NSSound(named: "Glass")?.play() }
            } else { panel.orderBack(nil) }
            Glass.pop(panel.contentView)
            c.covered()
            timer?.invalidate()
            timer = nil
        } else if keys { take() }
        if keys, a.talk { panel.makeFirstResponder(field) }
        if a.talk {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            // The next part of a question changes nothing that would be announced.
            timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.renew() }
            timer?.tolerance = 0.2
        }
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: "\(s.name) \(a.words)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private static let guardTime = 0.6

    private func count() {
        let n = c.calling().filter { $0.id != session }.count, was = more.stringValue
        more.stringValue = n > 0 ? "\(n) more" : ""
        if was != more.stringValue, choice == nil, !sent, panel.isVisible { tell() }
    }

    static let go = "Yes, go ahead"
    /// "This or that?" is not answered with yes.
    private static func yes(_ t: String) -> Bool {
        let end = t.split(separator: "\n").last { $0.contains("?") }.map { $0.lowercased() } ?? ""
        return !end.isEmpty && end.range(of: #"\b(or|which|what|who|where|when|why|how|nebo|který|která|které|co|jak|kde|kdy)\b"#, options: .regularExpression) == nil
    }
    private func agree() {
        guard ready, let a = ask, a.kind == "asks", Card.yes(a.what), !dirty else { return NSSound.beep() }
        send(0, Card.go)
    }

    private func placeholder(_ t: String) { field.placeholderAttributedString = NSAttributedString(string: t, attributes: [.font: field.font!, .foregroundColor: Glass.faint]) }

    /// The field grows with what is written.
    private func fit() {
        let h = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Card.width - 54, height: 1000)).height ?? 19
        deep.constant = min(max(h, 19), 118).rounded(.up) + 21
    }
    func controlTextDidChange(_: Notification) {
        let was = deep.constant
        fit()
        if was != deep.constant { place(false) }
    }

    private func tell(_ t: String? = nil) {
        links.isHidden = t != nil
        hint.isHidden = t == nil
        if let t { return hint.set(t, words: true) }
        links.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func link(_ t: String, _ f: @escaping () -> Void) { links.addArrangedSubview(Link(t, f)) }
        if choice != nil {
            link("⏎ send") { [weak self] in self?.write() }
            return link("esc back") { [weak self] in self?.back() }
        }
        let key = c.keys.name(.card), talk = ask?.talk ?? false
        // Its keys are always there to be read. Pale ones work once it has the
        // keyboard, which is what the first link is for; a click works anyway.
        let near = holds || c.holder is Frame
        func link(_ k: String, _ t: String, _ f: @escaping () -> Void) {
            links.addArrangedSubview(Link("\(k) \(t)", pale: !near && !(k.hasSuffix("⏎") && works("\r")), f))
        }
        func sign(_ k: String) -> String { talk || !holds && near || k == "⏎" ? "⌘\(k)" : k }
        if talk { placeholder(holds || key.isEmpty ? "Your answer, ⏎ sends it" : "Your answer  ·  \(key) to write") }
        if !holds, !key.isEmpty, !(talk && near) { links.addArrangedSubview(Link(near ? "\(key) keys" : "\(key) then") { [weak self] in self?.take() }) }
        link(sign("T"), "terminal") { [weak self] in self?.terminal() }
        if !more.stringValue.isEmpty { link(sign("N"), "next") { [weak self] in self?.next(skip: true) } }
        link(sign("⏎"), "go there") { [weak self] in self?.go() }
        if talk { link(sign("D"), "seen") { [weak self] in self?.seen() } }
        link(holds || !near ? "esc" : "⌘W", "later") { [weak self] in self?.putAway() }
        // The field says it as well.
        if talk, !fits { links.arrangedSubviews.first?.removeFromSuperview() }
        (rows.arrangedSubviews.first as? Row)?.pale(!works("y"))
    }

    /// Read, and nothing to say to it.
    private func seen() {
        guard let id = session, ask?.talk ?? false else { return }
        leave()
        Service.change(["seen", String(id)])
        next()
    }

    private func write() {
        if let choice { send(choice, field.stringValue) } else if ask?.talk ?? false { send(0, field.stringValue) }
    }

    /// Tables with their columns under each other; as plain lines if that is too wide.
    static func tables(_ lines: [String]) -> [String] {
        var out: [String] = [], rows: [[String]] = []
        func flush() {
            let n = rows.map(\.count).max() ?? 0, wide = (0..<n).map { i in rows.map { i < $0.count ? $0[i].count : 0 }.max() ?? 0 }
            let fits = wide.reduce(0) { $0 + $1 + 3 } < 66
            for r in rows {
                out.append(fits ? "\u{2502} " + r.enumerated().map { $1.padding(toLength: wide[$0], withPad: " ", startingAt: 0) }.joined(separator: " \u{2502} ") : r.filter { !$0.isEmpty }.joined(separator: "  ·  "))
            }
            rows = []
        }
        for l in lines {
            let t = l.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("|"), t.count > 1 else { flush(); out.append(l); continue }
            if t.allSatisfy({ "|-: ".contains($0) }) { continue }
            rows.append(t.dropFirst().dropLast(t.hasSuffix("|") ? 1 : 0).split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") })
        }
        flush()
        return out
    }

    private func fill(_ a: Ask) {
        box.isHidden = a.what.isEmpty
        guard !a.what.isEmpty else { return }
        let mono = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), out = NSMutableAttributedString()
        if a.kind == "plan" || a.talk {
            for l in Card.tables(a.what.components(separatedBy: "\n")) {
                let depth = l.prefix { $0 == "#" }.count, cells = l.hasPrefix("\u{2502}") || l.hasPrefix("    "), head = depth > 0 && l.dropFirst(depth).hasPrefix(" ")
                let t = head ? String(l.dropFirst(depth + 1)) : l.replacingOccurrences(of: "^(\\s*)[-*] ", with: "$1•  ", options: .regularExpression)
                let s = NSMutableAttributedString((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
                let r = NSRange(location: 0, length: s.length)
                s.addAttributes([.font: cells ? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular) : head ? Help.rounded(depth == 1 ? 16 : 14, .bold) : NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(head ? 1 : 0.88)], range: r)
                s.enumerateAttribute(.inlinePresentationIntent, in: r) { v, r, _ in
                    guard let n = (v as? NSNumber)?.uintValue else { return }
                    let i = InlinePresentationIntent(rawValue: n)
                    if i.contains(.code) { s.addAttribute(.font, value: mono, range: r) } else if i.contains(.stronglyEmphasized) { s.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .bold), range: r) }
                }
                s.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
                if t.drop(while: { $0 == " " }).hasPrefix("•  ") {
                    let p = NSMutableParagraphStyle()
                    p.headIndent = 13 + 4 * CGFloat(t.prefix { $0 == " " }.count)
                    s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
                }
                out.append(s)
            }
        } else {
            let still = NSMutableParagraphStyle()
            still.lineBreakMode = .byCharWrapping
            for l in a.what.components(separatedBy: "\n") {
                let plus = a.kind == "change" && l.hasPrefix("+"), minus = a.kind == "change" && l.hasPrefix("-")
                var at: [NSAttributedString.Key: Any] = [.font: mono, .paragraphStyle: still, .foregroundColor: plus ? NSColor(srgbRed: 0.72, green: 0.96, blue: 0.80, alpha: 1) : minus ? NSColor(srgbRed: 1, green: 0.76, blue: 0.79, alpha: 1) : NSColor.white.withAlphaComponent(a.kind == "change" ? 0.7 : 0.95)]
                if plus { at[.backgroundColor] = NSColor.systemGreen.withAlphaComponent(0.20) } else if minus { at[.backgroundColor] = NSColor.systemRed.withAlphaComponent(0.24) }
                out.append(NSAttributedString(string: l + "\n", attributes: at))
            }
        }
        out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1))
        text.textStorage?.setAttributedString(out)
        text.setFrameSize(NSSize(width: Card.width - 34, height: 10))
        if let m = text.layoutManager, let t = text.textContainer {
            m.ensureLayout(for: t)
            high.constant = min(m.usedRect(for: t).height + 20, a.talk ? 340 : 280).rounded(.up)
        }
        // Of its last words the end is what it wants to know.
        box.layoutSubtreeIfNeeded()
        a.talk ? text.scrollToEndOfDocument(nil) : text.scroll(.zero)
    }

    /// Under the menu bar, in the middle of the screen in use; it grows downwards.
    private func place(_ new: Bool) {
        body.layoutSubtreeIfNeeded()
        let h = (all.fittingSize.height + 15 + 13 + 18 + 14).rounded(.up)
        let area = (new ? NSScreen.main : panel.screen)?.visibleFrame ?? .zero
        var top = new ? area.maxY - 12 : panel.frame.maxY, x = new ? area.midX - Card.width / 2 : panel.frame.minX
        // Over gmux itself in its corner: what is written there is at the bottom.
        if new, let f = c.holder as? Frame {
            // Next to a pop-up, as something is being written there.
            let p = f.frame, side = [p.maxX + 10, p.minX - 10 - Card.width].first { $0 >= area.minX && $0 + Card.width <= area.maxX }
            if p.minY - 10 - h >= area.minY { (x, top) = (min(max(p.midX - Card.width / 2, area.minX + 8), area.maxX - Card.width - 8), p.minY - 10) } else if let side { (x, top) = (side, min(p.maxY, area.maxY - 12)) } else { (x, top) = (area.maxX - Card.width - 8, area.minY + 8 + h) }
        } else if new, c.inFront, let w = c.window {
            x = max(min(w.frame.maxX - Card.width - 16, area.maxX - Card.width - 8), area.minX + 8)
            top = min(w.frame.maxY - 62, area.maxY - 12)
        }
        panel.setFrame(NSRect(x: x, y: max(top - h, min(area.minY + 8, area.maxY - h)), width: Card.width, height: h), display: true)
    }

    // MARK: answering

    private var ready: Bool { ask != nil && !sent && CACurrentMediaTime() - since > Card.guardTime }

    private func choose(_ i: Int) {
        guard ready, let a = ask, a.choices.indices.contains(i) else { return }
        guard a.choices[i].text else { return send(i, "") }
        choice = i
        rows.isHidden = true
        pit.isHidden = false
        field.stringValue = ""
        placeholder(a.kind == "question" ? "Your answer" : "What should it do instead? Or just ⏎")
        fit()
        tell()
        place(false)
        if Controller.test == nil { panel.makeKey() }
        panel.makeFirstResponder(field)
    }

    private func back() {
        choice = nil
        pit.isHidden = true
        rows.isHidden = false
        panel.makeFirstResponder(nil)
        tell()
        place(false)
    }

    private func send(_ i: Int, _ words: String) {
        guard let id = session, let a = ask, !sent else { return }
        if a.talk { return reply(id, a, words) }
        // Its own field for words has to get some.
        if a.kind == "question" || a.kind == "plan", a.choices[i].text, words.isEmpty { return NSSound.beep() }
        sent = true
        rows.alphaValue = 0.4
        pit.isHidden = true
        tell("Sent")
        Service.ask(["do": "answer", "session": String(id), "id": a.id, "choice": i + 1, "text": words]) { [weak self] r in
            guard let self, self.session == id else { return }
            if let e = r?["error"] as? String ?? (r == nil ? "The service does not answer" : nil) {
                self.sent = false
                self.rows.isHidden = false
                self.choice = nil
                self.tell(e)
                self.place(false)
                self.rows.alphaValue = 1
                return self.renew()
            }
            // It is over once the agent says so. If it does not, there is more to it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.session == id, self.sent else { return }
                self.fetch(id, tries: 1) { b in
                    guard self.session == id else { return }
                    if let b, b.id != a.id { return self.show(id, b, keys: self.holds) }
                    if b == nil { return self.next() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, self.session == id, self.sent else { return }
                        self.sent = false
                        self.fetch(id, tries: 1) { b in if let b { self.show(id, b, keys: self.holds) } else { self.next() } }
                    }
                }
            }
        }
    }

    private func reply(_ id: Int, _ a: Ask, _ words: String) {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
        sent = true
        (rows.alphaValue, pit.alphaValue) = (0.4, 0.4)
        tell("Sent")
        Service.ask(["do": "reply", "session": String(id), "id": a.id, "text": words]) { [weak self] r in
            guard let self, self.session == id, self.ask?.id == a.id else { return }
            (self.sent, self.rows.alphaValue, self.pit.alphaValue) = (false, 1, 1)
            if let e = r?["error"] as? String ?? (r == nil ? "The service does not answer" : nil) { return self.tell(e) }
            self.left[id] = a.id
            self.next()
        }
    }

    private func command(_ k: String) {
        switch k {
        case "\r": go()
        case "w", ".": putAway()
        case "t": terminal()
        case "n": next(skip: true)
        case "y": agree()
        case "d": seen()
        default: break
        }
    }

    /// Whether this shortcut is for the card now. With the keyboard all are.
    /// Without it: over another pop-up too, as the one that came last. The main
    /// window keeps its own, and gives up only what means nothing there, and ⌘⏎,
    /// which Ghostty would make full screen of.
    private func works(_ k: String) -> Bool {
        guard k != "y" || ask?.kind == "asks" && Card.yes(ask?.what ?? "") else { return false }
        guard k != "d" || ask?.talk ?? false else { return false }
        return holds || c.holder is Frame || (["y", "\r"].contains(k) && c.holder === c.window)
    }

    /// A key on its way to another window of gmux. Only shortcuts: what is
    /// typed stays where it is typed.
    func takes(_ e: NSEvent) -> Bool {
        // ⌘W held down must not go on to end what is below.
        if e.isARepeat { return e.keyCode == took }
        took = nil
        let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
        guard panel.isVisible, !holds, e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
              ["\r", "w", ".", "t", "n", "y", "d"].contains(k), works(k) else { return false }
        // It was on its way before anyone could see the card.
        guard CACurrentMediaTime() - came > Card.guardTime else {
            // Or meant for the card, by someone quick: nobody wants full screen then.
            guard k == "\r", c.holder === c.window else { return false }
            took = e.keyCode
            return true
        }
        took = e.keyCode
        command(k)
        return true
    }

    private func key(_ e: NSEvent) -> Bool {
        let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if e.modifierFlags.contains(.command) {
            switch k {
            case "\r": e.modifierFlags.contains(.option) ? next(skip: true) : go()
            default: if e.modifierFlags.isDisjoint(with: [.option, .control]) { command(k) }
            }
            return true
        }
        if e.keyCode == 53 { putAway(); return true }
        // The fingers may still be on ⌃⌥ from the shortcut.
        let held = e.modifierFlags.intersection([.control, .option]), still = held == [.control, .option]
        guard !e.isARepeat, held.isEmpty || still else { return false }
        switch still ? "" : k {
        case "t": terminal()
        case "n": next(skip: true)
        default:
            guard let n = digit(e), n > 0, n <= ask?.choices.count ?? 0, ready else { return false }
            choose(n - 1)
        }
        return true
    }

    /// By place too: on many keyboards digits need shift.
    private func digit(_ e: NSEvent) -> Int? {
        let keys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        return e.characters.flatMap(Int.init) ?? keys.firstIndex(of: e.keyCode).map { $0 + 1 }
    }

    private func terminal() {
        guard let id = session else { return }
        close(back: false)
        c.look(into: id)
    }

    private func go() {
        guard let id = session else { return }
        close(back: false)
        c.present(id)
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)): write()
        case #selector(NSResponder.cancelOperation(_:)): choice != nil ? back() : putAway()
        default: return false
        }
        return true
    }

    func windowDidBecomeKey(_: Notification) {
        if !holds { before = lost.flatMap { CACurrentMediaTime() - $0.at < 0.5 ? $0.window : nil } }
        lost = nil
        holds = true
        tell()
        c.covered()
        if ask?.talk ?? false, field.currentEditor() == nil { panel.makeFirstResponder(field) }
    }
    func windowDidResignKey(_: Notification) {
        guard panel.isVisible else { return }
        holds = false
        if !sent { tell() }
        c.covered()
        c.quick.settle()
    }

    /// Another window has the keyboard now, or came where the card is.
    func changed(moved: Bool = false) {
        guard panel.isVisible else { return }
        if moved { place(true) }
        if !sent, choice == nil, hint.isHidden { tell() }
    }

    // MARK: for the self-test

    /// The links below as they read now.
    var offers: String { links.isHidden ? "" : links.arrangedSubviews.compactMap { $0.accessibilityLabel() }.joined(separator: "|") }
    var fits: Bool { links.fittingSize.width <= Card.width - 34 }
    func old() { (came, since) = (0, 0) }
    /// As if it got the keyboard from that window.
    func pretend(from w: NSWindow) { (lost, holds) = ((w, CACurrentMediaTime()), false); windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
    var writing: Bool { choice != nil && !pit.isHidden }
    var answered: Bool { sent }
    var place: NSRect { panel.frame }
    var hinted: String { links.isHidden ? hint.accessibilityLabel() ?? "" : "" }
    func write(_ t: String, send: Bool = true) {
        field.stringValue = t
        if send { write() }
    }
    func yes() { since = 0; agree() }
    var written: String { field.stringValue }
    var rowCount: Int { rows.arrangedSubviews.count }

    func press(_ n: Int, _ words: String? = nil) {
        since = 0
        choose(n - 1)
        if let words, choice != nil { send(n - 1, words) }
    }
    /// A key as it comes from the keyboard, with the text of the question clicked before.
    func type(_ s: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) {
        panel.makeFirstResponder(text)
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) { panel.sendEvent(e) }
    }
    func tooEarly(_ n: Int) { since = CACurrentMediaTime(); choose(n - 1) }
}

/// A line on glass that goes by itself: a shortcut that finds nothing to do says so.
final class Note {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 64), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let a = NSTextField(labelWithString: ""), b = NSTextField(labelWithString: ""), light = About.Light()
    private var turn = 0
    var words: String { panel.isVisible ? a.stringValue : "" }
    var number: Int { panel.windowNumber }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        a.font = Help.rounded(15, .bold)
        a.textColor = .white
        b.font = .systemFont(ofSize: 12.5)
        b.textColor = Glass.soft
        for t in [a, b] { t.lineBreakMode = .byTruncatingTail }
        let all = NSStackView(views: [a, b]), body = NSView()
        all.orientation = .vertical
        all.spacing = 2
        all.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(all)
        NSLayoutConstraint.activate([all.centerXAnchor.constraint(equalTo: body.centerXAnchor), all.centerYAnchor.constraint(equalTo: body.centerYAnchor), all.widthAnchor.constraint(lessThanOrEqualTo: body.widthAnchor, constant: -32)])
        panel.contentView = Glass.view(body, NSSize(width: 320, height: 64), radius: 22, light: light)
    }

    func show(_ t: String, _ s: String, _ tint: NSColor) {
        (a.stringValue, b.stringValue, b.isHidden) = (t, s, s.isEmpty)
        light.tone(tint)
        let area = NSScreen.main?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: area.midX - 160, y: area.maxY - 76, width: 320, height: 64), display: true)
        panel.alphaValue = 1
        if Controller.test == nil { panel.orderFrontRegardless() } else { panel.orderBack(nil) }
        Glass.pop(panel.contentView)
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: t, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        turn += 1
        let now = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in if self?.turn == now { self?.away() } }
    }

    func away() { panel.orderOut(nil) }
}

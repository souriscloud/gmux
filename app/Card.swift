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

    var words: String {
        switch kind {
        case "command": "wants to run a command"
        case "change": "wants to change " + ((about as NSString).lastPathComponent)
        case "question": "has a question"
        case "plan": "has a plan ready"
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
        private let cap = KeyCaps(), label = NSTextField(wrappingLabelWithString: ""), note = NSTextField(wrappingLabelWithString: "")
        var onPress: () -> Void = {}
        var tint = Help.lilac
        private let first: Bool
        private var over = false { didSet { paint() } }

        init(_ n: Int, _ c: Ask.Choice, _ tint: NSColor) {
            first = n == 1
            self.tint = tint
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 13
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            cap.set(String(n))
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
                words.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40), words.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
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

    private unowned let c: Controller
    private let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
    private let light = About.Light(), badge = NSImageView(), name = NSTextField(labelWithString: ""), sub = NSTextField(labelWithString: ""), more = NSTextField(labelWithString: "")
    private let scroll = NSScrollView(), text = NSTextView(), why = NSTextField(wrappingLabelWithString: ""), question = NSTextField(wrappingLabelWithString: "")
    private let rows = NSStackView(), field = NSTextField(), pit = NSView(), hint = KeyCaps(), all = NSStackView(), box = NSView()
    private var high: NSLayoutConstraint!
    private(set) var session: Int?
    private(set) var ask: Ask?
    /// The answer that waits for words.
    private var choice: Int?
    private var since = 0.0, sent = false, timer: Timer?
    /// Asks that were put away, by session: they do not come back by themselves.
    private var away: [Int: String] = [:]
    private var turn = 0
    var isVisible: Bool { panel.isVisible }
    var isKey: Bool { panel.isKeyWindow }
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
        field.cell?.isScrollable = true
        pit.wantsLayer = true
        pit.layer?.cornerRadius = 13
        pit.layer?.cornerCurve = .continuous
        pit.layer?.borderWidth = 1
        pit.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        pit.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.03, blue: 0.09, alpha: 0.5).cgColor
        field.translatesAutoresizingMaskIntoConstraints = false
        pit.addSubview(field)
        NSLayoutConstraint.activate([pit.heightAnchor.constraint(equalToConstant: 40), field.leadingAnchor.constraint(equalTo: pit.leadingAnchor, constant: 11), field.trailingAnchor.constraint(equalTo: pit.trailingAnchor, constant: -11), field.centerYAnchor.constraint(equalTo: pit.centerYAnchor)])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 10
        all.detachesHiddenViews = true
        let body = NSView()
        for v in [top, box, why, question, rows, pit] as [NSView] {
            all.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        }
        for v in [all, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            high, scroll.topAnchor.constraint(equalTo: box.topAnchor), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            all.topAnchor.constraint(equalTo: body.topAnchor, constant: 15), all.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16), all.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -16),
            hint.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 17), hint.topAnchor.constraint(equalTo: all.bottomAnchor, constant: 13),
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
        fetch(s.id, tries: 6) { [weak self] a in
            guard let self, !self.panel.isVisible else { return }
            guard let a else { return other() }
            if self.away[s.id] != a.id { self.show(s.id, a, keys: false) }
        }
    }

    /// Wanted by the person: with the keyboard; its terminal if there is no other way.
    func open(_ id: Int) {
        away[id] = nil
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
        if panel.isVisible { return panel.isKeyWindow ? putAway() : take() }
        if let s = c.asking() { return c.answer(s.id) }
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
    private func take() { if Controller.test == nil { panel.makeKey() } }

    func putAway() {
        if let session, let ask { away[session] = ask.id }
        close()
    }

    func close() {
        turn += 1
        timer?.invalidate()
        timer = nil
        panel.orderOut(nil)
        (session, ask, choice) = (nil, nil, nil)
    }

    /// Something changed: another question, or it was answered in its terminal.
    func update() {
        // Asked anew later, the same is news again.
        away = away.filter { c.session($0.key)?.doing.blocked ?? false }
        guard panel.isVisible, let id = session else { return }
        guard let s = c.session(id), s.doing.blocked, !c.isPrivate(id) else { return next() }
        count()
        renew()
    }

    private func renew() {
        guard let id = session, !sent else { return }
        fetch(id, tries: 1) { [weak self] a in
            guard let self, self.session == id, !self.sent, let a, a.id != self.ask?.id else { return }
            self.show(id, a, keys: self.panel.isKeyWindow)
        }
    }

    /// The one after this, of those that wait.
    private func next(skip: Bool = false) {
        let keys = panel.isKeyWindow
        if skip, let session, let ask { away[session] = ask.id }
        let list = c.blocked().filter { $0.id != session }
        func look(_ i: Int) {
            guard list.indices.contains(i) else { return close() }
            fetch(list[i].id, tries: 1) { [weak self] a in
                guard let self else { return }
                if let a, self.away[list[i].id] != a.id { self.show(list[i].id, a, keys: keys) } else { look(i + 1) }
            }
        }
        look(0)
    }

    private func fetch(_ id: Int, tries: Int, always: Bool = false, _ done: @escaping (Ask?) -> Void) {
        // It comes over everything, for whoever looks.
        guard !c.isPrivate(id) else { return done(nil) }
        let n = turn
        Service.ask(["do": "ask", "session": String(id)]) { [weak self] r in
            guard let self, always || self.turn == n else { return }
            if let v = r?["value"], !(v is NSNull), let d = try? JSONSerialization.data(withJSONObject: v), let a = try? JSONDecoder().decode(Ask.self, from: d) { return done(a) }
            // It says that it waits a moment before it draws what for.
            guard tries > 1, self.c.session(id)?.doing.blocked ?? false else { return done(nil) }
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
        for (i, x) in a.choices.enumerated() {
            let r = Row(i + 1, x, tint)
            r.onPress = { [weak self] in self?.choose(i) }
            rows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        rows.isHidden = false
        pit.isHidden = true
        tell()
        place(new)
        // Whoever clicks or types right now meant what was there before.
        since = CACurrentMediaTime()
        rows.alphaValue = 0.55
        NSAnimationContext.runAnimationGroup { $0.duration = Card.guardTime; self.rows.animator().alphaValue = 1 }
        if new {
            if Controller.test == nil {
                keys ? panel.makeKeyAndOrderFront(nil) : panel.orderFrontRegardless()
                if !keys, c.world.layout.on("notify") { NSSound(named: "Glass")?.play() }
            } else { panel.orderBack(nil) }
            Glass.pop(panel.contentView)
            timer?.invalidate()
            // The next part of a question changes nothing that would be announced.
            timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.renew() }
            timer?.tolerance = 0.2
        } else if keys { take() }
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: "\(s.name) \(a.words)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private static let guardTime = 0.6

    private func count() {
        let n = c.blocked().filter { $0.id != session }.count
        more.stringValue = n > 0 ? "\(n) more" : ""
    }

    private func tell(_ t: String? = nil) {
        let key = c.keys.name(.card)
        hint.set(t ?? (choice != nil ? "⏎ send  esc back" : (panel.isKeyWindow || key.isEmpty ? "" : "\(key) for keys  ") + "T terminal  N next  ⌘⏎ go there  esc later"), words: true)
    }

    private func fill(_ a: Ask) {
        box.isHidden = a.what.isEmpty
        guard !a.what.isEmpty else { return }
        let mono = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular), out = NSMutableAttributedString()
        if a.kind == "plan" {
            for l in a.what.components(separatedBy: "\n") {
                let depth = l.prefix { $0 == "#" }.count, head = depth > 0 && l.dropFirst(depth).hasPrefix(" ")
                let t = head ? String(l.dropFirst(depth + 1)) : l
                let s = NSMutableAttributedString((try? AttributedString(markdown: t, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(t))
                let r = NSRange(location: 0, length: s.length)
                s.addAttributes([.font: head ? Help.rounded(depth == 1 ? 16 : 14, .bold) : NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white.withAlphaComponent(head ? 1 : 0.88)], range: r)
                s.enumerateAttribute(.inlinePresentationIntent, in: r) { v, r, _ in
                    guard let n = (v as? NSNumber)?.uintValue else { return }
                    let i = InlinePresentationIntent(rawValue: n)
                    if i.contains(.code) { s.addAttribute(.font, value: mono, range: r) } else if i.contains(.stronglyEmphasized) { s.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .bold), range: r) }
                }
                s.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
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
            high.constant = min(m.usedRect(for: t).height + 20, 280).rounded(.up)
        }
        text.scroll(.zero)
    }

    /// Under the menu bar, in the middle of the screen in use; it grows downwards.
    private func place(_ new: Bool) {
        body.layoutSubtreeIfNeeded()
        let h = (all.fittingSize.height + 15 + 13 + 18 + 14).rounded(.up)
        let area = (new ? NSScreen.main : panel.screen)?.visibleFrame ?? .zero
        let top = new ? area.maxY - 12 : panel.frame.maxY, x = new ? area.midX - Card.width / 2 : panel.frame.minX
        panel.setFrame(NSRect(x: x, y: top - h, width: Card.width, height: h), display: true)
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
        field.placeholderAttributedString = NSAttributedString(string: a.kind == "question" ? "Your answer" : "What should it do instead? Or just ⏎", attributes: [.font: field.font!, .foregroundColor: Glass.faint])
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
                    if let b, b.id != a.id { return self.show(id, b, keys: self.panel.isKeyWindow) }
                    if b == nil { return self.next() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, self.session == id, self.sent else { return }
                        self.sent = false
                        self.fetch(id, tries: 1) { b in if let b { self.show(id, b, keys: self.panel.isKeyWindow) } else { self.next() } }
                    }
                }
            }
        }
    }

    private func key(_ e: NSEvent) -> Bool {
        let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
        if e.modifierFlags.contains(.command) {
            if k == "\r" { go() } else if k == "w" || k == "." { putAway() }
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
        close()
        c.look(into: id)
    }

    private func go() {
        guard let id = session else { return }
        close()
        c.present(id)
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy s: Selector) -> Bool {
        switch s {
        case #selector(NSResponder.insertNewline(_:)): if let choice { send(choice, field.stringValue) }
        case #selector(NSResponder.cancelOperation(_:)): back()
        default: return false
        }
        return true
    }

    func windowDidBecomeKey(_: Notification) { tell() }
    func windowDidResignKey(_: Notification) { if panel.isVisible, !sent { tell() } }

    // MARK: for the self-test

    var writing: Bool { choice != nil && !pit.isHidden }
    var answered: Bool { sent }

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

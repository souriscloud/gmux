import AppKit
import Carbon.HIToolbox
import GhosttyKit

/// The window: a space's tabs on the left, the chosen one on the right.
final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static let test = ProcessInfo.processInfo.environment["GMUX_TEST"]
    static let defaults = test == nil ? UserDefaults.standard : UserDefaults(suiteName: "gmux-test")!

    private let dark: Void = Ghostty.shared.darken()      // first of all
    let service = Service()
    var world = World()
    /// When a session was last in use, and what of it was reported as seen.
    private var visits: [Int: Int] = [:], visit = 0, told: [Int: Int] = [:]
    private var spaceID = Controller.defaults.integer(forKey: "space")
    /// The tab last used in each space, the session last used in each tab.
    private var lastTab: [Int: Int] = [:], lastSession: [Int: Int] = [:]
    private var wanted: Int?
    /// Spaces are known: there is a service, and it answers.
    var connected: Bool { !world.layout.spaces.isEmpty }
    /// The last search through all sessions.
    /// Sessions that ended lately, once ⌘K has asked for them.
    var ended: [Entry]?
    var found: (text: String, lines: [(Int, String)]?) = ("", nil)
    var window: NSWindow!
    let stage = Stage()
    private(set) lazy var sidebar = Sidebar(self)
    let palette = Palette(), menus = Menu(), folders = Folders()
    var bar: MenuBar!
    let header = Header()
    private(set) lazy var peek = Peek()
    private(set) lazy var card = Card(self)
    private(set) lazy var quick = Quick(self)
    let keys = Hotkeys()
    private(set) lazy var overview = Overview(self)
    let unlock = Unlock()
    /// Shown in a window of their own.
    var outside: [Int] { [peek.session, quick.session].compactMap { $0 } }
    let notifier = Notifier()
    let updater = Updater()
    private(set) lazy var info = About(self)
    private(set) lazy var manual = Help(self)
    private(set) lazy var style = Style(self)
    /// As the service sent it; `world` is that without what is locked away.
    var raw = World()
    /// The private tab that is open.
    var opened: Int?
    /// While a program asks: whether it runs in a session, and why not.
    var inside = false, refusal: String?
    private let empty = NSTextField(labelWithString: "")

    var current: Space? { world.layout.shown.first { $0.id == spaceID } ?? world.layout.shown.first }
    var tint: NSColor { Tint.color(current?.color ?? "") ?? .controlAccentColor }
    var tab: Item? { stage.tab }
    var focused: Int? { stage.focused }
    func session(_ id: Int) -> Session? { world.sessions.first { $0.id == id } }

    /// Its own name, or what is in it.
    func title(_ t: Item) -> String {
        let names = t.sessions.compactMap { session($0)?.name }
        guard t.name.isEmpty || !t.isSplit else { return t.name }
        return NSOrderedSet(array: names).array.map { $0 as! String }.joined(separator: " + ")
    }

    func applicationDidFinishLaunching(_: Notification) {
        menu()
        // Holding a key repeats it, as in every terminal, instead of offering accents.
        UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])
        // ⌃1 to ⌃9 by place: on many keyboards digits need shift, and menus do not find them.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self.map { $0.card.takes(e) || $0.digit(e) } ?? false ? nil : e }
        setUpPrivate()
        stage.elsewhere = { [weak self] in self?.outside ?? [] }
        keys.onPress = { [weak self] in $0 == .card ? self?.card.call() : self?.quick.toggle() }
        keys.start()
        Standstill.watch()
        quick.onKey = { [weak self] in self?.guardTyping() }
        for f in [quick, peek] as [Frame] { f.onMore = { [weak self] in if $0.modifierFlags.contains(.option), $0.charactersIgnoringModifiers == "\r" { self?.answerNext() } } }
        peek.onClosed = { [weak self] in if let self, self.quick.isVisible { self.give(keyboard: self.quick) } }
        peek.onFocus = { [weak self] in
            self?.covered()
            self?.quick.settle()
        }
        notifier.first = { [weak self] s, away, other in
            guard let self else { return }
            let told = { if away, self.world.layout.on("notify") { other() } }
            // Read and left alone a moment ago: they know.
            if !away, let v = self.visited[s.id], v >= s.since ?? 0 { return }
            if self.calls(s) { self.card.offer(s, else: told) } else { told() }
        }
        bar = MenuBar(self)     // before the window: that may become key at once
        Ghostty.shared.onAction = { [weak self] in self?.handle($0) ?? false }
        stage.onFocus = { [weak self] in self?.focus($0) }
        stage.onClose = { [weak self] in self?.end([$0]) }
        // Most often its session ended, and the list says so in a moment.
        stage.onLost = { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.mend() } }
        stage.onRatio = { Service.edit("ratio", ["id": $0, "ratio": $1]) }
        stage.onDrop = { [weak self] in self?.drop($0, on: $1, $2) }
        Ghostty.shared.onSearch = { [weak self] t, n, i in
            guard let bar = self?.stage.search else { return }
            if n == nil, i == nil { if self?.stage.current?.term === t { self?.stage.find() } } else if bar.term === t { bar.found(total: n, at: i) }
        }
        notifier.tame = { [weak self] in self?.isPrivate($0.id) ?? true ? $0.veiled : $0 }
        notifier.onOpen = { [weak self] in self?.present($0) }
        notifier.onAnswer = { [weak self] in self?.answer($0) }
        notifier.start()
        stage.onEven = { [weak self] in if let t = self?.tab { Service.edit("even", ["id": t.id]) } }
        stage.paneMenu = { [weak self] in self?.menuSession($0) }

        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        empty.textColor = .secondaryLabelColor
        empty.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(empty)
        NSLayoutConstraint.activate([empty.centerXAnchor.constraint(equalTo: stage.centerXAnchor), empty.centerYAnchor.constraint(equalTo: stage.centerYAnchor)])

        let split = NSSplitViewController()
        let left = NSViewController(), right = NSViewController()
        left.view = sidebar
        // Below the title bar, so it never covers a line of text.
        let host = NSView()
        stage.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stage)
        right.view = host
        let side = NSSplitViewItem(sidebarWithViewController: left)
        side.minimumThickness = 200
        side.maximumThickness = 360
        split.addSplitViewItem(side)
        split.addSplitViewItem(NSSplitViewItem(viewController: right))
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor), stage.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: host.safeAreaLayoutGuide.leadingAnchor), stage.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            host.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])

        window = (Controller.test == "shots" ? Posed.self : NSWindow.self).init(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "gmux"
        window.titleVisibility = .hidden        // the header has it
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.delegate = self
        let toolbar = NSToolbar()
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
        window.addTitlebarAccessoryViewController(header)
        setUpHeader()
        // The title bar continues the terminal's background.
        let strip = header.wash
        strip.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(strip)
        overview.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(overview)
        NSLayoutConstraint.activate([overview.topAnchor.constraint(equalTo: stage.topAnchor), overview.bottomAnchor.constraint(equalTo: stage.bottomAnchor), overview.leadingAnchor.constraint(equalTo: stage.leadingAnchor), overview.trailingAnchor.constraint(equalTo: stage.trailingAnchor)])
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: host.topAnchor), strip.bottomAnchor.constraint(equalTo: stage.topAnchor),
            strip.leadingAnchor.constraint(equalTo: stage.leadingAnchor), strip.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        glaze()
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        if Updater.background {
            if Controller.test == nil { window.setFrameAutosaveName("main") }
            NSApp.setActivationPolicy(.accessory)
        } else if Controller.test == nil {
            window.setFrameAutosaveName("main")
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else {
            window.orderBack(nil)       // tests must not take the keyboard
        }

        folders.refresh()
        service.onWorld = { [weak self] in self?.update($0) }
        service.watch()
        startUpdates()
        palette.tone = { [weak self] in self?.tint ?? Help.lilac }
        peek.tint = palette.tone
        listen()
        startTest()
    }

    /// See-through, if the person's Ghostty is.
    private func glaze() {
        let b = Ghostty.shared.background, clear = b.alphaComponent < 1 && !full
        window.isOpaque = !clear
        window.backgroundColor = clear ? .white.withAlphaComponent(0.001) : b.withAlphaComponent(1)
        if clear { ghostty_set_window_background_blur(Ghostty.shared.app, Unmanaged.passUnretained(window).toOpaque()) }
    }

    /// In full screen nothing is behind the window but grey, and while it grows
    /// the blur would be made anew for every picture.
    private var full = false { didSet { if full != oldValue { glaze() } } }
    func windowWillEnterFullScreen(_: Notification) { full = true }
    func windowDidFailToEnterFullScreen(_: NSWindow) { full = false }
    func windowDidExitFullScreen(_: Notification) { full = false }

    /// Their Ghostty settings, read again.
    @objc func reloadGhostty() {
        let wrong = Ghostty.shared.reload()
        glaze()
        header.wash.recolour()
        stage.recolour()
        for p in [peek, quick] as [Frame] { p.recolour() }
        refresh()
        card.note.show(wrong == nil ? "Ghostty settings read again" : "Something in them is wrong", wrong ?? "", tint)
    }

    private var typing: TerminalView? { NSApp.keyWindow?.firstResponder as? TerminalView ?? stage.current?.term }
    @objc func bigger() { typing?.act("increase_font_size:1") }
    @objc func smaller() { typing?.act("decrease_font_size:1") }
    @objc func normalSize() { typing?.act("reset_font_size") }

    /// How long somebody waits or works is said in minutes, so that often it
    /// is written anew; not for a window nobody sees.
    private var clock: Timer?
    private func pace() {
        guard clock == nil, window.isVisible, stage.onScreen, world.sessions.contains(where: { $0.doing.needs || $0.doing == .working }) else { return }
        clock = .scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            self?.clock = nil
            self?.refresh()
        }
        clock?.tolerance = 10
    }

    // MARK: what is shown

    func update(_ new: World) {
        let was = world
        raw = new
        world = veiled(new)
        if connected { Ghostty.shared.keep(new.layout.lines) }
        for p in stage.panes where session(p.session) == nil { stage.drop(p) }

        if let w = wanted, let t = world.layout.tab(with: w) {
            wanted = nil
            show(t, w)
        } else if window.isVisible, let s = current {
            if let t = s.tabs.first(where: { $0.id == tab?.id }) {
                if t != tab { show(t, focused.flatMap { t.sessions.contains($0) ? $0 : nil }, asked: false) }
            } else {
                // Its tab is gone: the one that took its place.
                let old = was.layout.space(s.id)?.tabs.firstIndex { $0.id == tab?.id }
                let near = focused.flatMap { f in s.tabs.first { $0.sessions.contains(f) } }
                show(near ?? last(s) ?? old.flatMap { s.tabs.isEmpty ? nil : s.tabs[min($0, s.tabs.count - 1)] } ?? s.tabs.last, near == nil ? nil : focused, asked: false)
            }
        }
        mend()
        // Marked from the command line, under their eyes.
        if let f = focused, isSeen(f), session(f)?.marked ?? false, !(was.sessions.first { $0.id == f }?.marked ?? false) { here = f }
        refresh()
        if let id = peek.session { peek.update(session(id), session(id).map(look) ?? .init()) }
        quick.renew()
        card.update()
        // Without a connection nobody has stopped waiting.
        if connected { notifier.update(wanting(world.sessions).filter { !inView($0.id) && !outside.contains($0.id) }, on: ["notify", "cards", "replies"].contains(where: world.layout.on),
                        away: { [weak self] in !(self?.inFront ?? false) }, still: { [weak self] in self?.inView($0) ?? true ? nil : self?.session($0) }) }
    }

    /// A terminal can lose its connection, as when the service was started
    /// again. If nobody else shows that session now, it comes back here.
    private var mended = 0.0
    private func mend() {
        func lost() -> Bool { window.isVisible && tab?.sessions.contains { id in stage.pane(id) == nil && !outside.contains(id) && session(id)?.attached == false } ?? false }
        guard lost() else { return }
        // Not again and again, should it fail each time.
        let wait = max(0, mended + 1.5 - CACurrentMediaTime())
        if wait > 0 { return DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.05) { [weak self] in if lost() { self?.mend() } } }
        mended = CACurrentMediaTime()
        stage.show(tab, focus: focused)
    }

    private func last(_ s: Space) -> Item? { s.tabs.first { $0.id == lastTab[s.id] } }

    /// `asked`: by the person, and not because something changed.
    private func show(_ t: Item?, _ focus: Int?, step: Int = 0, asked: Bool = true) {
        // Looking at anything else locks it again.
        if opened != nil, t?.id != opened {
            opened = nil
            world = veiled(raw)
        }
        if asked {
            overview.close()
            moves += 1
            card.arrived(t?.sessions ?? [])
        }
        // They want it here now.
        if asked, let p = peek.session, t?.sessions.contains(p) ?? false { peek.close() }
        if asked, let q = quick.session, t?.sessions.contains(q) ?? false { quick.leave() }
        if let t, let s = world.layout.space(of: t.id) {
            spaceID = s.id
            lastTab[s.id] = t.id
            Controller.defaults.set(s.id, forKey: "space")
        }
        stage.tint = tint
        stage.show(t, focus: focus ?? lastSession[t?.id ?? 0].flatMap { t!.sessions.contains($0) ? $0 : nil })
        if let t, let f = focused { lastSession[t.id] = f }
        if here != focused { here = nil }
        seen()
        refresh(step)
        sidebar.reveal()
    }

    /// The same once more, locked or open by now.
    func relook() { if tab != nil { show(tab, focused, asked: false) } else { refresh() } }

    private func focus(_ id: Int) {
        if let t = tab { lastSession[t.id] = id }
        if here != id { here = nil }
        seen()
        refresh()
    }

    /// While a password is asked for, no other app may listen to the keyboard.
    private var guarded = false
    private func guardTyping() {
        let at = peek.isKeyWindow ? peek.session : quick.isKeyWindow ? quick.session : window.isKeyWindow || Controller.test == "secret" ? focused : nil
        let on = at.flatMap(session)?.secret ?? false
        guard on != guarded else { return }
        guarded = on
        if on { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }

    @objc func about() { info.open() }

    @objc func openHelp() { manual.open() }
    @objc func shortcuts() { manual.open("keys") }
    @objc func written() { palette.open(Page("Commands") { self.help($0) }, over: window) }
    @objc func openHome() { NSWorkspace.shared.open(URL(string: "https://github.com/souriscloud/gmux")!) }

    /// Everything around the terminals, from what is known now.
    private func refresh(_ step: Int = 0) {
        StateView.animates = world.layout.on("animation")
        stage.tint = tint
        for p in stage.visible where p.split { if let s = session(p.session) { p.bar.set(s, look(s), world.layout) } }
        sidebar.update(by: step)
        let s = focused.flatMap(session)
        let (name, sub) = (tab.map(title) ?? current?.name ?? "gmux", s.map { $0.detail + ($0.git.isEmpty ? "" : "  ·  " + $0.git) } ?? "")
        if window.title != name { window.title = name }
        if window.subtitle != sub { window.subtitle = sub }
        let bare = stage.visible.isEmpty
        empty.stringValue = !connected ? (Service.isStopped ? "The service is stopped\nStart it from the menu bar" : "")
            : tab == nil ? "Nothing in “\(current?.name ?? "gmux")” yet\n⌘T starts a session\n⌘K does everything else"
            : outside.contains(where: tab!.sessions.contains) ? "Open in the small window" : ""
        empty.isHidden = !bare
        stage.layer?.backgroundColor = bare ? Ghostty.shared.background.cgColor : nil
        guardTyping()
        header.set(headline(), s, world.layout)
        palette.renew()
        overview.update()
        unlock.update(world.sessions.map { isPrivate($0.id) ? $0.veiled : $0 }, tint)
        // The one in view needs no pointer to itself.
        let waiting = world.sessions.filter { $0.attention && !isSeen($0.id) }.count
        bar.update(waiting: world.layout.on("menubar") ? waiting : 0)
        NSApp.dockTile.badgeLabel = waiting > 0 && world.layout.on("dock") ? String(waiting) : nil
        seen()
        pace()
    }

    /// For the self-test, whose window is never in front.
    var posed: Bool?
    /// Where the keyboard is, or a card over it that was just answered.
    var inFront: Bool { posed ?? (window.isKeyWindow || (NSApp.isActive && card.isKey)) }
    /// Its terminal is there to be read, in this part or another.
    func inView(_ id: Int) -> Bool {
        isSeen(id) || (inFront && window.isVisible && !overview.isOpen && !stage.locked && (stage.zoomed ? focused == id : tab?.sessions.contains(id) ?? false))
    }
    /// Whether it comes with a card by itself.
    func calls(_ s: Session) -> Bool { (s.doing.blocked && world.layout.on("cards")) || (s.wonders && world.layout.on("replies")) }

    func isSeen(_ id: Int) -> Bool { !overview.isOpen && (window.isKeyWindow || Controller.test != nil) && focused == id }

    /// How a session looks: what just finished under someone's eyes is not news.
    func look(_ s: Session) -> StateView.Look {
        let d = s.doing == .done && isSeen(s.id) && !(s.marked ?? false) ? .idle : s.doing
        return .init(doing: d, muted: d.needs ? !s.attention : world.layout.mute(s.id) == "all", progress: s.progress, busy: s.kind == .shell && s.busy)
    }

    private func seen() {
        guard let f = focused, let s = session(f), isSeen(f) else { return }
        visit += 1
        visits[f] = visit
        visited[f] = Int(Date().timeIntervalSince1970)
        // What was marked here waits until they come back to it.
        if here == f { return }
        if s.doing == .done || s.doing == .error, told[f] != s.since {
            told[f] = s.since
            Service.change(["seen", String(f)])
        }
    }

    /// Who waits, the blocked ones first, then who was not looked at longest.
    func wanting(_ all: [Session]) -> [Session] {
        all.filter(\.attention).sorted {
            ($0.doing.blocked ? 0 : 1, visits[$0.id] ?? 0, $0.since ?? 0) < ($1.doing.blocked ? 0 : 1, visits[$1.id] ?? 0, $1.since ?? 0)
        }
    }

    /// Whoever has a question that can be answered from here, as `blocked`.
    func calling() -> [Session] { wanting(world.sessions).filter { calls($0) && !inView($0.id) && !outside.contains($0.id) } }

    func waiting(here: Bool) -> [Session] {
        let mine = Set(current?.sessions ?? [])
        return wanting(world.sessions.filter { mine.contains($0.id) == here && $0.id != focused })
    }

    // MARK: going places

    /// Those open in their own window, unless they are private: it has no lock.
    private func isQuick(_ id: Int) -> Bool { !isPrivate(id) && world.layout.space(of: world.layout.tab(with: id)?.id)?.isQuick ?? false }

    func select(tab id: Int) {
        guard let t = world.layout.item(id), !t.group else { return }
        if let s = t.sessions.first, isQuick(s) { return quick.come(s) }
        show(t, nil)
    }

    func select(session id: Int) {
        guard let t = world.layout.tab(with: id) else { return }
        if isQuick(id) { return quick.come(id) }
        let from = index(spaceID), s = world.layout.space(of: t.id)
        show(t, id, step: index(s?.id ?? 0) - from)
        stage.focus(id)
    }

    private func index(_ space: Int) -> Int { world.layout.spaces.firstIndex { $0.id == space } ?? 0 }

    /// Counts what was chosen, by the person or a program.
    private var moves = 0
    /// To a space that is only being made, unless something else is chosen meanwhile.
    func make(_ space: String, _ done: @escaping (Int) -> Void = { _ in }) {
        let was = moves
        Service.edit("add_space", ["name": space]) { [self] id in
            guard let id else { return }
            if moves == was { go(id) }
            done(id)
        }
    }

    func go(_ space: Int) {
        moves += 1
        guard let s = world.layout.space(space) else {
            // Just made; the list with it is on its way.
            spaceID = space
            return
        }
        let step = index(space) - index(spaceID)
        spaceID = space
        Controller.defaults.set(space, forKey: "space")
        show(last(s) ?? s.tabs.first, nil, step: step)
    }

    func stepSpace(_ by: Int) {
        let all = world.layout.shown, i = index(spaceID) + by
        if all.indices.contains(i) { go(all[i].id) }
    }

    private func step(_ by: Int) {
        let all = current?.tabs ?? []
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == tab?.id } ?? 0
        show(all[(i + by + all.count) % all.count], nil)
    }

    // MARK: changing things

    func send(_ item: Int, to space: Int) { Service.edit("move", ["id": item, "space": space]) }

    /// A session out of its split; `done` gets its new tab.
    func takeOut(_ session: Int, _ done: @escaping (Int) -> Void) {
        guard let t = world.layout.tab(with: session) else { return }
        guard t.isSplit else { return done(t.id) }
        Service.edit("break", ["session": session]) { if let id = $0 { done(id) } }
    }

    func split(_ id: Int, down: Bool, _ agent: Agent = .shell) {
        guard let s = session(id) else { return }
        start(Folder(s.cwd), agent, ["split": id, "down": down])
    }

    func start(_ folder: Folder, _ agent: Agent, _ place: [String: Any], task: String = "") {
        // At the size it will have, so nothing has to be drawn twice.
        var size = stage.current?.term.grid ?? Controller.defaults.string(forKey: "grid")
        if place["split"] == nil, !(tab?.isSplit ?? false), let size { Controller.defaults.set(size, forKey: "grid") }
        if place["split"] == nil, tab?.isSplit ?? false { size = Controller.defaults.string(forKey: "grid") }
        if place["split"] != nil, let g = size?.split(separator: "x").compactMap({ Int($0) }), g.count == 2 {
            size = place["down"] as? Bool == true ? "\(g[0])x\(max(g[1] / 2 - 2, 2))" : "\(max(g[0] / 2 - 1, 2))x\(max(g[1] - 1, 2))"
        }
        present(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Service.new(in: folder.path, agent: agent, size: size, place: place, task: task)
            DispatchQueue.main.async {
                if let id = Int(r.out), r.code == 0 {
                    self.wanted = id
                    self.update(self.world)
                } else {
                    tell("The session did not start", r.out)
                }
            }
        }
    }

    /// Brings the window back, with this session if one is given.
    func present(_ id: Int?) {
        if let id, isQuick(id) { return quick.come(id) }
        if Controller.test == nil {
            NSApp.setActivationPolicy(.regular)
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        } else if !window.isVisible {
            window.orderBack(nil)
        }
        if let id { select(session: id) } else if tab == nil { update(world) }
    }

    private func open(_ p: Page) {
        if Controller.test == nil { NSApp.activate() }
        palette.open(p, over: window)
        folders.refresh { [weak self] in self?.palette.reload(keep: true) }
    }

    @objc func newSession() { open(newPage()) }
    @objc func commands() { open(commandPage()) }
    @objc func addSpace() { open(newSpace()) }
    /// The menu's shortcuts reach here from every window of the app. In one of
    /// the others they are not about the session behind it.
    func stray() -> Bool { other(close: false) }
    private func other(close: Bool = true) -> Bool {
        // What these would change cannot be seen.
        if overview.isOpen, NSApp.keyWindow == nil || NSApp.keyWindow === window {
            if close { overview.close() } else { NSSound.beep() }
            return true
        }
        guard let k = NSApp.keyWindow, k !== window, k.sheetParent !== window else { return false }
        if close { k === palette.window ? palette.close() : k.performClose(nil) } else { NSSound.beep() }
        return true
    }

    private func digit(_ e: NSEvent) -> Bool {
        let keys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        guard e.modifierFlags.intersection([.command, .control, .option, .shift]) == .control, e.window === window, let i = keys.firstIndex(of: e.keyCode), world.layout.shown.indices.contains(i) else { return false }
        go(world.layout.shown[i].id)
        return true
    }

    @objc func splitRight() { if other(close: false) { return }; if let f = focused { split(f, down: false) } }
    @objc func splitDown() { if other(close: false) { return }; if let f = focused { split(f, down: true) } }
    @objc func endSession() { if other() { return }; if let f = focused { end([f]) } }
    @objc func endTab() { if other() { return }; if let t = tab { end(t.sessions) } }
    @objc func endSpace() { if let s = current { end(s.sessions) } }
    @objc func endAll() { if other() { return }; end(world.sessions.map(\.id)) }
    @objc func goto(_ i: NSMenuItem) { if let all = current?.tabs, all.indices.contains(i.tag) { show(all[i.tag], nil) } }
    @objc func gotoSpace(_ i: NSMenuItem) { if world.layout.shown.indices.contains(i.tag) { go(world.layout.shown[i.tag].id) } }
    @objc func next() { step(1) }
    @objc func previous() { step(-1) }
    @objc func nextSpace() { stepSpace(1) }
    @objc func previousSpace() { stepSpace(-1) }
    /// Those that are muted too: the person asks.
    func asking() -> Session? { blocked().first ?? world.sessions.first { $0.doing.blocked && !isSeen($0.id) && !outside.contains($0.id) } }
    @objc func nextHere() {
        if let s = waiting(here: true).first { return select(session: s.id) }
        let n = waiting(here: false).count
        card.note.show("Nobody else waits in this space", n > 0 ? "\(n) in other spaces  ·  ⌥⌘U" : "", tint)
    }
    @objc func nextElsewhere() {
        if let s = waiting(here: false).first { return select(session: s.id) }
        let n = waiting(here: true).count
        card.note.show("Nobody waits in another space", n > 0 ? "\(n) in this one  ·  ⇧⌘U" : "", tint)
    }
    /// A question first, then whoever is finished: what it said can be answered too.
    @objc func answerNext() {
        // There already, it only lacks the keyboard.
        if card.isVisible, !card.isKey { return card.call() }
        if let s = blocked().first ?? calling().first ?? wanting(world.sessions).first(where: { $0.talks && !inView($0.id) && !outside.contains($0.id) }) { answer(s.id) } else { card.nobody() }
    }
    /// The banner: on a card if it has something to say, or else there.
    func answerElsewhere() {
        guard let s = waiting(here: false).first else { return }
        if s.doing.blocked || s.talks { answer(s.id) } else { select(session: s.id) }
    }
    /// Its sign again until they come back to it.
    @objc func markSession() {
        guard !stray(), let f = focused, let s = session(f) else { return }
        if s.marked ?? false { here = nil; return Service.change(["seen", String(f)]) }
        here = f
        Service.change(["mark", String(f)])
    }
    @objc func toggleOverview() {
        if overview.isOpen { return overview.close() }
        present(nil)
        overview.open()
    }
    /// From when to when nobody was at gmux, if that was for longer.
    var gone: (from: Double, to: Double)?
    private var wentAway: Double?
    func applicationDidBecomeActive(_: Notification) { came(Date().timeIntervalSince1970) }
    func came(_ now: Double) {
        if let w = wentAway, now - w > 600 { gone = (w, now) }
        wentAway = nil
    }
    func went(_ now: Double) { wentAway = wentAway ?? now }

    @objc func quickTerminal() { quick.toggle() }
    @objc func callCard() { card.call() }
    /// Those that cannot go on without an answer and are not in view.
    func blocked() -> [Session] { wanting(world.sessions).filter { $0.doing.blocked && !isSeen($0.id) && !outside.contains($0.id) } }
    /// Its window came, went, or lost the keyboard.
    /// The window of ours that has the keyboard.
    var holder: NSWindow? { posedHolder ?? NSApp.keyWindow }
    var posedHolder: NSWindow?
    func isCovered(_ f: Frame) -> Bool { card.isVisible && !card.isKey && holder === f }
    /// The card came, went, or another window has the keyboard: shortcuts mean something else.
    func covered() {
        quick.covered(isCovered(quick))
        peek.covered(isCovered(peek))
        card.changed()
    }
    private(set) var given: NSWindow?
    func give(keyboard w: NSWindow) {
        given = w
        // Another app has it by now: that is where the person is.
        guard Controller.test == nil, w.isVisible, w is Frame || NSApp.isActive else { return }
        w.makeKeyAndOrderFront(nil)
    }

    func quickChanged() {
        covered()
        guardTyping()
        mend()
        refresh()
    }
    @objc func nameIt() { style.open() }
    @objc func nameSpace() { style.open(.space) }
    @objc func find() { if !overview.isOpen { stage.find() } }
    @objc func findNext() { stage.search.step(false) }
    @objc func findPrevious() { stage.search.step(true) }

    /// Marked while in view, so that is not yet the time to clear it.
    private var here: Int?
    /// When each was in view last, in seconds since 1970.
    private var visited: [Int: Int] = [:]

    var hidden = false      // for the self-test: as if behind other windows

    /// What it asks, on a card; or its terminal, if a card cannot say it.
    func answer(_ id: Int) {
        if stage.focused == id, window.isKeyWindow, !hidden, !overview.isOpen { return }
        // Not over other apps, whoever looks at them.
        if isPrivate(id) { return present(id) }
        guard let s = session(id) else { return }
        if (s.doing.blocked && world.layout.on("cards")) || s.talks { card.open(id) } else { look(into: id) }
    }

    /// The main window lets go of it, as a session shows in one place at a time.
    func free(_ id: Int) {
        if peek.session == id { peek.close() }
        if let p = stage.pane(id) { stage.drop(p) }
    }

    /// Its terminal in a small window of its own, which goes when it is answered.
    func look(into id: Int) {
        guard let s = session(id) else { return }
        if isPrivate(id) { return present(id) }
        if quick.session == id { quick.leave() }
        // A session shows in one place at a time.
        if let p = stage.pane(id) {
            if stage.visible.contains(p), window.isVisible, window.occlusionState.contains(.visible), !hidden { return present(id) }
            // Only the terminal: its tab stays, or the next change would bring it back here.
            stage.drop(p)
        }
        peek.onKey = { [weak self] in self?.guardTyping() }
        peek.onGo = { [weak self] in self?.present($0) }
        peek.show(s, look(s))
        refresh()
    }

    /// Cut off by a restart, and told to go on.
    func carryOn(_ all: [Session]) {
        for s in all { Service.change(["send", String(s.id), "The terminal was restarted while you were working. Check what is already done, then continue where you left off."]) }
    }

    /// The service does this by itself too; here at once, and it says what it left alone.
    func freshen() {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Service.run(["refresh"])
            DispatchQueue.main.async {
                tell(r.out.isEmpty ? "Claude is up to date in every session" : "Claude in your sessions", r.out)
            }
        }
    }

    /// The one that ended last, or the one with this key.
    func reopen(_ key: Int? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Service.run(["reopen"] + (key.map { [String($0)] } ?? []), env: Service.terminal)
            DispatchQueue.main.async { [self] in
                guard r.code == 0, let id = Int(r.out) else { return card.note.show("Nothing to reopen", r.out.replacingOccurrences(of: "gmux: ", with: ""), tint) }
                present(nil)
                wanted = id
                update(world)
            }
        }
    }
    @objc func reopenLast() { reopen() }

    /// Another one beside it, which knows the same conversation.
    func fork(_ id: Int) {
        Service.change(["fork", String(id)]) { [self] new in
            wanted = new
            update(world)
        }
    }

    func showChanges(_ s: Session) {
        let place = String(decoding: (try? JSONSerialization.data(withJSONObject: ["split": s.id])) ?? Data(), as: UTF8.self)
        Service.change(["new", "-n", "changes", "-C", s.cwd, "--place", place, "--", "/bin/bash", (Bundle.main.resourcePath ?? "") + "/shell/changes.sh"]) { id in
            self.wanted = id
            self.update(self.world)
        }
    }

    func showCosts() {
        Service.change(["new", "-n", "costs", "-C", NSHomeDirectory(), "--", "/bin/sh", "-c", "\"$0\" stats | less -S", Service.tool.path]) { id in
            self.wanted = id
            self.update(self.world)
        }
    }

    @objc func settings() { open(settingsPage()) }
    @objc func zoom() { stage.zoomed.toggle() }
    @objc func arrowKey(_ i: NSMenuItem) {
        let (dx, dy) = [(-1, 0), (1, 0), (0, -1), (0, 1)][i.tag % 10]
        if i.tag < 10 { stage.grow(dx, dy) } else if i.tag < 20 { swap(dx, dy) } else if let t = tab { shift(t, dy) }
    }

    func swap(_ dx: Int, _ dy: Int) {
        if let f = focused, let n = stage.neighbour(CGFloat(dx), CGFloat(dy)) { Service.edit("swap", ["a": f, "b": n]) }
    }

    /// Up or down among its neighbours.
    func shift(_ i: Item, _ by: Int) {
        guard let s = world.layout.space(of: i.id) else { return }
        let g = world.layout.group(of: i.id), list = g?.tabs ?? s.items
        guard let n = list.firstIndex(where: { $0.id == i.id }), list.indices.contains(n + by) else { return }
        Service.edit("move", ["id": i.id, "space": s.id, "group": g?.id, "at": n + by])
    }

    /// Something was dropped on a part: on an edge it goes there, in the middle they change places.
    private func drop(_ cargo: Cargo, on session: Int, _ side: Stage.Side) {
        let f: [String: Any] = ["with": session, "down": side == .top || side == .bottom, "before": side == .left || side == .top]
        switch cargo {
        case let .session(x):
            if side == .middle { Service.edit("swap", ["a": x, "b": session]) } else { Service.edit("join", f.merging(["session": x]) { $1 }) }
        case let .item(i):
            if let x = world.layout.item(i), !x.isSplit, side == .middle, let a = x.sessions.first { Service.edit("swap", ["a": a, "b": session]) } else { Service.edit("join_tab", f.merging(["id": i]) { $1 }) }
        }
    }

    @objc func paneLeft() { if let s = stage.neighbour(-1, 0) { stage.focus(s) } }
    @objc func paneRight() { if let s = stage.neighbour(1, 0) { stage.focus(s) } }
    @objc func paneUp() { if let s = stage.neighbour(0, -1) { stage.focus(s) } }
    @objc func paneDown() { if let s = stage.neighbour(0, 1) { stage.focus(s) } }

    private func handle(_ a: ghostty_action_s) -> Bool {
        switch a.tag {
        case GHOSTTY_ACTION_NEW_TAB, GHOSTTY_ACTION_NEW_WINDOW: newSession()
        case GHOSTTY_ACTION_NEW_SPLIT:
            let d = a.action.new_split
            if d == GHOSTTY_SPLIT_DIRECTION_DOWN || d == GHOSTTY_SPLIT_DIRECTION_UP { splitDown() } else { splitRight() }
        case GHOSTTY_ACTION_GOTO_TAB:
            let n = Int(a.action.goto_tab.rawValue), all = current?.tabs ?? []
            if n == -1 { step(-1) } else if n == -2 { step(1) } else if n == -3, let t = all.last { show(t, nil) } else if all.indices.contains(n - 1) { show(all[n - 1], nil) }
        case GHOSTTY_ACTION_GOTO_SPLIT:
            if stray() { return true }
            switch a.action.goto_split {
            case GHOSTTY_GOTO_SPLIT_LEFT: paneLeft()
            case GHOSTTY_GOTO_SPLIT_RIGHT: paneRight()
            case GHOSTTY_GOTO_SPLIT_UP: paneUp()
            case GHOSTTY_GOTO_SPLIT_DOWN: paneDown()
            default:
                let all = tab?.sessions ?? [], by = a.action.goto_split == GHOSTTY_GOTO_SPLIT_PREVIOUS ? -1 : 1
                if all.count > 1, let i = all.firstIndex(where: { $0 == focused }) { stage.focus(all[(i + by + all.count) % all.count]) }
            }
        case GHOSTTY_ACTION_RESIZE_SPLIT:
            if stray() { return true }
            switch a.action.resize_split.direction {
            case GHOSTTY_RESIZE_SPLIT_LEFT: stage.grow(-1, 0)
            case GHOSTTY_RESIZE_SPLIT_RIGHT: stage.grow(1, 0)
            case GHOSTTY_RESIZE_SPLIT_UP: stage.grow(0, -1)
            default: stage.grow(0, 1)
            }
        case GHOSTTY_ACTION_EQUALIZE_SPLITS: if !stray(), let t = tab { Service.edit("even", ["id": t.id]) }
        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM: if !stray() { zoom() }
        // Ghostty calls from inside the surface that would go.
        case GHOSTTY_ACTION_CLOSE_TAB: DispatchQueue.main.async { self.endTab() }
        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN: if !stray() { window.toggleFullScreen(nil) }
        default: return false
        }
        return true
    }

    // MARK: window

    /// The window goes, the menu bar item and the sessions stay.
    func windowWillClose(_: Notification) {
        lock()
        overview.close()
        stage.clear()
        NSApp.setActivationPolicy(.accessory)
        // Nobody looks now. Not at once: some open it again right away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in if self?.updater.ready != nil { self?.updateReady() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }
    @objc func closeToMenuBar() { window.performClose(nil) }
    func applicationWillTerminate(_: Notification) { updater.install() }
    func reallyQuit() { NSApp.terminate(nil) }

    /// The programs, the service and its keeper, and the app: nothing stays.
    /// What was open is noted, so it comes back when gmux is opened again.
    @objc func quitCompletely() {
        guard may(world.sessions.map(\.id)) else { return }
        let go = { [self] in
            let shown = window.isVisible
            window.orderOut(nil)
            Service.quit { [self] ok in
                if ok { return reallyQuit() }
                if shown { window.makeKeyAndOrderFront(nil) }
                tell("gmux could not quit", "The background service does not stop. Your sessions may still be running.")
            }
        }
        let live = world.sessions, busy = live.filter(\.busy)
        if busy.isEmpty || !world.layout.on("confirm") { return go() }
        let back = world.layout.on("resume"), lost = back ? busy.filter { !($0.resumes ?? false) } : busy
        func names(_ a: [Session]) -> String { a.prefix(12).map { "• \($0.name) — \($0.label)" + ($0.doing == .working ? ", working right now" : "") }.joined(separator: "\n") + (a.count > 12 ? "\n…and \(a.count - 12) more" : "") }
        let a = NSAlert()
        a.messageText = "Quit gmux and stop everything?"
        a.informativeText = "These programs are stopped:\n\n" + names(busy) + "\n\n"
            + (!back ? "They do not come back, as reopening sessions is switched off." : "When you open gmux again, agents go on in their conversations and shells in their folders."
                + (lost.isEmpty ? "" : " Not started again: " + lost.prefix(12).map(\.name).joined(separator: ", ") + (lost.count > 12 ? " and more" : "") + "."))
        a.addButton(withTitle: "Quit").hasDestructiveAction = true
        a.window.identifier = Controller.ending
        a.addButton(withTitle: "Cancel")
        if window.isVisible, !window.isMiniaturized { return a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { go() } } }
        NSApp.activate()
        if a.runModal() == .alertFirstButtonReturn { go() }
    }

    func windowDidBecomeKey(_: Notification) { keyChanged(true) }
    func windowDidResignKey(_: Notification) { keyChanged(false) }
    private func keyChanged(_ on: Bool) {
        if on || !(peek.isKeyWindow || quick.isKeyWindow) { ghostty_app_set_focus(Ghostty.shared.app, on) }
        stage.visible.forEach { $0.term.windowFocus(on) }
        guardTyping()
        covered()
        if on {
            quick.settle()
            seen()
            refresh()
            if let p = peek.session, tab?.sessions.contains(p) ?? false { peek.close() }
            stage.veil.listen()
        } else { stage.veil.stop() }
    }
    func windowDidChangeOcclusionState(_: Notification) {
        stage.visible.forEach { $0.term.setVisible(stage.onScreen) }
        if window.occlusionState.contains(.visible) { update(world) }
    }
    // What happened while it was out of sight.
    func windowDidDeminiaturize(_: Notification) { update(world) }
    func applicationDidResignActive(_: Notification) {
        went(Date().timeIntervalSince1970)
        menus.close()
        here = nil
    }
    func applicationDidUnhide(_: Notification) { update(world) }
    func windowDidChangeScreen(_: Notification) { stage.panes.forEach { $0.term.moved() } }
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        present(nil)
        return true
    }

    private func menu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title), holder = NSMenuItem()
            items.forEach(m.addItem)
            holder.submenu = m
            main.addItem(holder)
        }
        func item(_ t: String, _ a: Selector, _ k: String, _ m: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            i.tag = tag
            return i
        }
        func arrow(_ k: Int) -> String { String(UnicodeScalar(k)!) }
        let (up, down, left, right) = (arrow(NSUpArrowFunctionKey), arrow(NSDownArrowFunctionKey), arrow(NSLeftArrowFunctionKey), arrow(NSRightArrowFunctionKey))
        let toCard = item("Keyboard to the Answer Card, or Away", #selector(callCard), "", []), toQuick = item("Quick Terminal", #selector(quickTerminal), "", [])
        keys.items = [.card: toCard, .quick: toQuick]
        add("gmux", [
            item("About gmux", #selector(about), ""), item("Check for Updates…", #selector(checkForUpdates), ""), .separator(),
            item("Command Palette…", #selector(commands), "k"), item("Settings…", #selector(settings), ","), item("Reload Ghostty Settings", #selector(reloadGhostty), ",", [.command, .shift]), .separator(), item("Hide gmux", #selector(NSApplication.hide), "h"),
            item("Close to Menu Bar", #selector(closeToMenuBar), "q"), item("Quit gmux, Keep Sessions Running", #selector(NSApplication.terminate), ""), item("Quit gmux Completely…", #selector(quitCompletely), "q", [.command, .option]),
        ])
        add("Session", [
            item("New Session…", #selector(newSession), "t"), item("Split Right", #selector(splitRight), "d"), item("Split Down", #selector(splitDown), "d", [.command, .shift]), .separator(),
            item("Reopen Ended Session", #selector(reopenLast), "t", [.command, .shift]), item("Mark as Waiting, or Not", #selector(markSession), "m", [.command, .shift]),
            item("Make Private, Lock or Unlock", #selector(lockTab), "l"), .separator(),
            item("End Session", #selector(endSession), "w"), item("End Whole Split", #selector(endTab), "w", [.command, .shift]),
            item("End All in This Space…", #selector(endSpace), ""), item("End All Sessions…", #selector(endAll), "w", [.command, .option]),
        ])
        add("Edit", [item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll), "a"), .separator(),
                     item("Find…", #selector(find), "f"), item("Find Next", #selector(findNext), "g"), item("Find Previous", #selector(findPrevious), "g", [.command, .shift]), .separator(),
                     item("Name and Colour…", #selector(nameIt), "r"), item("Name and Colour of the Space…", #selector(nameSpace), "r", [.command, .shift]), .separator(),
                     item("Bigger Text", #selector(bigger), "+"), item("Smaller Text", #selector(smaller), "-"), item("Normal Text", #selector(normalSize), "0")])
        add("Space", [
            item("New Space…", #selector(addSpace), "n", [.command, .shift]), item("Next Space", #selector(nextSpace), right, [.command, .option, .control]), item("Previous Space", #selector(previousSpace), left, [.command, .option, .control]), .separator(),
        ] + (1...9).map { item("Space \($0)", #selector(gotoSpace(_:)), String($0), .control, tag: $0 - 1) })
        let ways = [("Left", left), ("Right", right), ("Up", up), ("Down", down)]
        add("Split", [item("Zoom This Part", #selector(zoom), "\r", [.command, .shift]), .separator()]
            + ways.enumerated().map { item("Move Divider \($1.0)", #selector(arrowKey(_:)), $1.1, [.command, .control], tag: $0) } + [.separator()]
            + ways.enumerated().map { item("Swap \($1.0)", #selector(arrowKey(_:)), $1.1, [.command, .option, .shift], tag: 10 + $0) } + [.separator()]
            + [item("Move Tab Up", #selector(arrowKey(_:)), up, [.command, .control, .shift], tag: 22), item("Move Tab Down", #selector(arrowKey(_:)), down, [.command, .control, .shift], tag: 23)])
        add("Go", [
            item("Overview", #selector(toggleOverview), "o", [.command, .shift]), .separator(),
            item("Next Waiting Here", #selector(nextHere), "u", [.command, .shift]), item("Next Waiting in Another Space", #selector(nextElsewhere), "u", [.command, .option]), item("Answer the Next One Here", #selector(answerNext), "\r", [.command, .option]), toCard, toQuick, .separator(),
            item("Next Tab", #selector(next as () -> Void), "]", [.command, .shift]), item("Previous Tab", #selector(previous), "[", [.command, .shift]), .separator(),
            item("Part to the Left", #selector(paneLeft), left, [.command, .option]), item("Part to the Right", #selector(paneRight), right, [.command, .option]),
            item("Part Above", #selector(paneUp), up, [.command, .option]), item("Part Below", #selector(paneDown), down, [.command, .option]), .separator(),
            item("Show or Hide Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]), .separator(),
        ] + (1...9).map { item("Tab \($0)", #selector(goto(_:)), String($0), tag: $0 - 1) })
        add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:)), ""), item("Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]), .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), ""),
        ])
        add("Help", [item("gmux Help", #selector(openHelp), "?", .command), item("Keyboard Shortcuts", #selector(shortcuts), "/", .command), item("Everything You Can Write in ⌘K", #selector(written), ""), item("gmux on GitHub", #selector(openHome), "")])
        NSApp.windowsMenu = main.item(withTitle: "Window")?.submenu ?? main.items.dropLast().last?.submenu
        NSApp.helpMenu = main.items.last?.submenu
        NSApp.mainMenu = main
    }
}

let controller = Controller()
let app = NSApplication.shared
app.setActivationPolicy(.regular)
if Install.needed {
    app.finishLaunching()
    Install.offer()
}
app.delegate = controller
app.run()

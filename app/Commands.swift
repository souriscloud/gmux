import AppKit
import ServiceManagement
import UniformTypeIdentifiers

/// Everything that can be done, once: ⌘K and the right-click menus show the same list.
struct Command {
    var symbol: String
    var title: String
    var keys = ""
    var action: Entry.Action
    var also = ""

    init(_ symbol: String, _ title: String, _ keys: String = "", also: String = "", page: Page) { (self.symbol, self.title, self.keys, self.also, action) = (symbol, title, keys, also, .page(page)) }
    init(_ symbol: String, _ title: String, _ keys: String = "", also: String = "", _ run: @escaping () -> Void) { (self.symbol, self.title, self.keys, self.also, action) = (symbol, title, keys, also, .run(run)) }

    var icon: NSImage? { NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
}

extension Controller {
    // MARK: ⌘K

    func commandPage() -> Page {
        var all: [Entry]?
        let p = Page("Search, or write a command: claude ~/folder") { [self] q in
            if all == nil {
                let (waiting, rest) = (wanting(world.sessions).map(entry), world.sessions.filter { !$0.attention }.map(entry))
                let s = focused.map(sessionCommands) ?? [], t = tab.map(tabCommands) ?? []
                let g = world.layout.group(of: tab?.id).map(groupCommands) ?? [], here = current.map(spaceCommands) ?? []
                let list = [Command("plus", "New Session…", "⌘T", page: newPage())] + going() + s + t + g + here + others()
                all = waiting + list.map { Entry($0.icon, $0.title, keys: $0.keys, also: $0.also, $0.action) } + rest
            }
            return typed(q) + Entry.filter(q, all ?? [])
        }
        p.hint = "? commands you can write   → complete   ⏎ choose"
        return p
    }

    private func going() -> [Command] {
        let back = Page("Reopen") { [self] q in
            if ended == nil {
                ended = []
                Service.ask(["do": "ended"]) { [weak self] r in
                    self?.ended = (r?["value"] as? [[String: Any]])?.compactMap { e in
                        guard let key = e["key"] as? Int, let name = e["name"] as? String else { return nil }
                        let a = Agent(rawValue: e["agent"] as? String ?? "") ?? .shell, at = (e["at"] as? Int).map { RelativeDateTimeFormatter().localizedString(for: Date(timeIntervalSince1970: Double($0)), relativeTo: Date()) }
                        return Entry(a.badge(20), name, [(e["cwd"] as? String).map { ($0 as NSString).abbreviatingWithTildeInPath }, at].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "), .run { self?.reopen(key) })
                    } ?? []
                    self?.palette.reload(keep: true)
                }
            }
            return Entry.filter(q, ended ?? [])
        }
        ended = nil
        let cut = world.sessions.filter { $0.message == Session.interrupted && $0.kind != .shell }
        return [Command("square.grid.2x2", "Overview", "⇧⌘O", also: "all sessions dashboard everything status master") { self.toggleOverview() },
         Command("bell.badge", "Next Waiting Here", "⇧⌘U", also: "attention approval jump") { self.nextHere() },
         Command("bell.and.waves.left.and.right", "Next Waiting in Another Space", "⌥⌘U", also: "attention approval jump elsewhere") { self.nextElsewhere() },
         Command("rectangle.on.rectangle", "Answer the Next One Here", "⌥⌘⏎", also: "approval question peek small window card reply") { self.answerNext() },
         Command("arrow.uturn.backward", "Reopen Ended Session", "⇧⌘T", also: "undo closed last restore back") { self.reopen() },
         Command("clock.arrow.circlepath", "Reopen Another One…", also: "closed ended sessions list restore", page: back),
         Command("bolt.fill", "Quick Terminal", keys.name(.quick), also: "drop down popup hotkey quake global") { self.quickTerminal() },
         Command("magnifyingglass", "Find in This Terminal…", "⌘F", also: "search text") { self.find() }]
            + (cut.isEmpty ? [] : [Command("play.circle", cut.count == 1 ? "Continue Interrupted Work in “\(cut[0].name)”" : "Continue Interrupted Work in \(cut.count) Sessions", also: "resume restart carry on") { self.carryOn(cut) }])
    }

    // MARK: settings

    static let features: [(String, String, String)] = [
        ("resume", "Reopen sessions after a restart", "agents in their conversations, shells in their folders"),
        ("carry_on", "Continue interrupted work by itself", "tells agents that were cut off by a restart to go on"),
        ("after_limit", "Go on after a usage limit", "tells Codex when its limit has reset, and Claude if the Mac slept; otherwise Claude does it itself"),
        ("fresh", "Update Claude in the background", "sessions that wait get the new version, in their conversation"),
        ("agents_end", stopping, "all sessions, gmux stop and restart, from inside a session; off: only you"),
        ("agents_answer", answering, "approvals, questions and passwords in other sessions; off: only you"),
        ("ssh", "Terminfo over SSH", "installs Ghostty's on a machine when you connect; off: plain xterm there"),
        ("notify", "Notifications", "while gmux is not in front"),
        ("cards", "Answer cards", "what an agent cannot go on without; off: a notification"),
        ("replies", "Reply cards", "when Claude or Codex stops with a question in its last words"),
        ("unlock", "Who asks 1Password", "says next to its window which session it is, and what for"),
        ("git", "Branch and changed files", "in the title and in splits"),
        ("update", "Update by itself", "at once while the window is closed, otherwise when you say so"),
        ("stats", "Record of what gmux costs", "memory, processor, standstills; numbers only, only on this Mac; ⌘K: What gmux Costs"),
        ("finished", "Finished work calls for you", "off: only approvals, questions and errors do"),
        ("elsewhere", "Banner for other spaces", "over the space icons"),
        ("animation", "Animations", "spinners, pulses and slides"),
        ("context", "Context gauge", "in the header and under the agent's icon"),
        ("limits", "Usage limits", "in the header"),
        ("claude_meter", "Read Claude's numbers", "through its status line, for new sessions"),
        ("dock", "Count on the Dock icon", ""),
        ("menubar", "Count in the menu bar", ""),
        ("swipe", "Swipe between spaces", "two fingers on the sidebar"),
        ("wash", "Space colour in the sidebar", ""),
        ("confirm", "Ask before ending a program", ""),
    ]

    func options() -> [Entry] {
        Controller.features.map { k, t, d in
            let on = world.layout.on(k)
            let i = NSImage(systemSymbolName: on ? "checkmark.circle.fill" : "circle", accessibilityDescription: on ? "on" : "off")!.withSymbolConfiguration(.init(paletteColors: [on ? .systemGreen : .tertiaryLabelColor]))
            return Entry(i, t, d.isEmpty ? (on ? "on" : "off") : d, also: "settings on off feature", .toggle { Service.edit("option", ["key": k, "on": !self.world.layout.on(k)]) })
        }
    }

    /// The two shortcuts that work in every app.
    func shortcutEntries() -> [Entry] {
        [(Hotkeys.Which.card, "Shortcut for the Answer Card"), (.quick, "Shortcut for the Quick Terminal")].map { w, t in
            let now = keys.key(w), i = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
            let page = Page.list(t) { [self] in
                Hotkeys.choices[w]!.map { k in Entry(NSImage(systemSymbolName: k == now ? "checkmark.circle.fill" : "circle", accessibilityDescription: nil), k.name, k == now ? "now" : "", .run { self.setShortcut(w, k) }) }
                    + [Entry(NSImage(systemSymbolName: now == nil ? "checkmark.circle.fill" : "circle", accessibilityDescription: nil), "None", now == nil ? "now" : "", .run { self.setShortcut(w, nil) })]
            }
            return Entry(i, t, now?.name ?? "none", also: "hotkey global keyboard settings", .page(page))
        }
    }

    private func setShortcut(_ w: Hotkeys.Which, _ k: Hotkeys.Key?) {
        if let k, keys.key(w == .card ? .quick : .card) == k { return tell("That one is in use", "\(k.name) is the other shortcut already.") }
        keys.set(w, k)
        if let k, keys.taken.contains(w.rawValue) { tell("\(k.name) belongs to another app", "macOS did not give it to gmux. Choose another one in Settings.") }
    }

    /// How much there is to scroll back to.
    func historyPage() -> Page {
        Page("Lines to Keep, or a Number") { [self] q in
            let now = world.layout.lines
            func entry(_ n: Int, _ d: String) -> Entry {
                Entry(NSImage(systemSymbolName: n == now ? "checkmark.circle.fill" : "text.line.first.and.arrowtriangle.forward", accessibilityDescription: nil), "\(n.formatted()) lines", n == now ? "now" : d, .run { Service.edit("history", ["lines": n]) })
            }
            let digits = q.filter(\.isNumber)
            if let n = Int(digits), n > 0 { return [entry(min(max(n, 100), 1_000_000), "for every session")] }
            // The one that is set first: a careless Return then changes nothing.
            return [entry(now, "")] + [(10_000, "least memory"), (25_000, ""), (50_000, "as it comes"), (100_000, ""), (250_000, "days of output")].filter { $0.0 != now }.map(entry)
        }
    }

    /// What a click on a path opens.
    private func editorEntry() -> Entry {
        let now = Links.editor
        return Entry(NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil), "Editor for Files", now.map(Links.name) ?? "none", also: "open path click default app settings", .page(.list("Editor for Files") {
            Links.editors.map { u in
                let i = NSWorkspace.shared.icon(forFile: u.path)
                i.size = NSSize(width: 20, height: 20)
                return Entry(i, Links.name(u), u == now ? "now" : "", .run { Controller.defaults.set(Bundle(url: u)?.bundleIdentifier, forKey: "editor") })
            }
        }))
    }

    func settingsPage() -> Page {
        let p = Page("Settings") { [self] in
            let i = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
            return Entry.filter($0, options() + [Entry(i, "Scrollback", "\(world.layout.lines.formatted()) lines", also: "history length lines buffer settings", .page(historyPage())), editorEntry()] + shortcutEntries())
        }
        p.hint = "⏎ on or off"
        return p
    }

    func muting(_ id: Int, _ what: String, _ now: String) -> [Entry] {
        [("done", "Mute \(what): Finished", "approvals, questions and errors still call"), ("all", "Mute \(what): Everything", "nothing calls"), ("", "Mute \(what): Off", "")].map { m, t, d in
            Entry(NSImage(systemSymbolName: m.isEmpty ? "bell" : m == "all" ? "bell.slash.fill" : "bell.slash", accessibilityDescription: nil), t, m == now ? "now" : d, .run { Service.edit("set", ["id": id, "mute": m]) })
        }
    }

    private func mutePage(_ id: Int, _ what: String, _ now: String) -> Page { .list("Mute") { self.muting(id, what, now) } }

    func entry(_ s: Session) -> Entry {
        let at = world.layout.space(of: world.layout.tab(with: s.id)?.id)?.name ?? ""
        return Entry(s.kind.badge(20), s.name, (s.doing == .working ? "working · " + (s.ago.isEmpty ? "" : s.ago + " · ") : "") + s.detail + " · " + at, also: "go to switch", .run { self.select(session: s.id) })
    }

    func others() -> [Command] {
        var c = [Command("square.stack.3d.up.badge.plus", "New Space…", page: newSpace())]
        for (i, s) in world.layout.shown.enumerated() where s.id != current?.id { c.append(Command("arrow.right.square", "Go to Space “\(s.name)”", i < 9 ? "⌃\(i + 1)" : "") { self.go(s.id) }) }
        c += [
            Command("sidebar.left", "Show or Hide Sidebar", "⌃⌘S") { NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil) },
            Command("pencil.and.outline", "Name and Colour…", "⌘R", also: "rename title color session split group space tab") { self.nameIt() },
            Command("textformat.size.larger", "Bigger Text", "⌘+", also: "font size zoom increase") { self.bigger() },
            Command("textformat.size.smaller", "Smaller Text", "⌘-", also: "font size zoom decrease") { self.smaller() },
            Command("textformat.size", "Normal Text", "⌘0", also: "font size zoom reset") { self.normalSize() },
            Command("arrow.clockwise", "Reload Ghostty Settings", "⇧⌘,", also: "config configuration theme font read again") { self.reloadGhostty() },
            Command("arrow.triangle.2.circlepath", "Update Claude in Sessions That Wait", also: "restart version upgrade refresh") { self.freshen() },
            Command("gearshape", "Settings…", "⌘,", also: "options features preferences on off", page: settingsPage()),
            updater.ready.map { Command("arrow.down.circle.fill", "Restart gmux to Update to \($0.version)", also: "upgrade install") { self.updateNow() } } ?? Command("arrow.down.circle", "Check for Updates…", also: "version upgrade") { self.checkForUpdates() },
            Command("sparkles", "About gmux and What's New", also: "version changelog notes release") { self.about() },
            Command("questionmark.circle", "Help", "⇧⌘/", also: "manual documentation how guide") { self.openHelp() },
            Command("keyboard", "Keyboard Shortcuts", "⌘/", also: "keys map cheat sheet practice list") { self.shortcuts() },
            Command("wand.and.sparkles", "Teach Agents About gmux…", also: "skill mcp automation claude codex") { self.manual.open("agents") },
            Command("text.cursor", "Commands You Can Write", also: "help verbs", page: Page("Commands") { self.help($0) }),
            Command("xmark.circle.fill", "End All Sessions…", "⌥⌘W", also: "quit kill stop close everything") { self.end(self.world.sessions.map(\.id)) },
            Command("sunrise", SMAppService.mainApp.status == .enabled ? "Do Not Open at Login" : "Open at Login", also: "start autostart startup mac") { self.bar.login() },
        ]
        c += Service.isStopped ? [Command("play", "Start Service", also: "background") { Service.start() }] : [
            Command("gauge.with.dots.needle.33percent", "What gmux Costs", also: "stats performance memory cpu footprint log speed health") { self.showCosts() },
            Command("arrow.clockwise.circle", "Restart Service…", also: "background") { if self.may(self.world.sessions.map(\.id)) { self.bar.restart() } },
            Command("stop.circle", "Stop Service…", also: "background end all") { if self.may(self.world.sessions.map(\.id)) { self.bar.stop() } },
        ]
        c += [
            Command("power", "Quit gmux Completely…", "⌥⌘Q", also: "exit stop service everything full") { self.quitCompletely() },
            Command("moon", "Quit gmux, Keep Sessions Running", also: "exit background") { self.reallyQuit() },
        ]
        return c
    }

    // MARK: sessions, tabs, groups

    func sessionCommands(_ id: Int) -> [Command] {
        guard let s = session(id), let t = world.layout.tab(with: id) else { return [] }
        var c = [
            Command("square.split.2x1", "Split Right", "⌘D") { self.split(id, down: false) },
            Command("square.split.1x2", "Split Down", "⇧⌘D") { self.split(id, down: true) },
            Command("rectangle.split.2x1", "Split With…", also: "claude codex cursor antigravity agent session join", page: splitPage(id)),
            Command("pencil", "Rename Session…", page: renameSession(id)),
        ]
        if [.claude, .codex].contains(s.kind), s.resumes ?? false {
            c.insert(Command("arrow.triangle.branch", "Fork Conversation to the Right", also: "branch copy duplicate split second try") { self.fork(id) }, at: 3)
        }
        c.append(Command(s.marked ?? false ? "bell.slash" : "bell.badge", s.marked ?? false ? "No Longer Waiting" : "Mark as Waiting", id == focused ? "⇧⌘M" : "", also: "unread later remind attention again") {
            if id == self.focused { self.markSession() } else { Service.change([s.marked ?? false ? "seen" : "mark", String(id)]) }
        })
        if !(s.hidden ?? false) {
            c += [
                Command("folder", "Show in Finder", also: "open folder reveal directory") { NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd)) },
                Command("doc.on.doc", "Copy Folder Path", also: "clipboard directory cwd") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(s.cwd, forType: .string)
                },
            ]
        }
        if !s.git.isEmpty { c.append(Command("plus.forwardslash.minus", "Show Changes on \(s.git)", also: "git diff status branch") { self.showChanges(s) }) }
        if t.isSplit {
            c += [
                Command("arrow.up.left.and.arrow.down.right", stage.zoomed ? "Show the Whole Split" : "Zoom This Part", "⇧⌘⏎", also: "full maximize") { self.zoom() },
                Command("arrow.right.to.line", "Wider", "⌃⌘→", also: "resize bigger") { self.stage.grow(1, 0) }, Command("arrow.left.to.line", "Narrower", "⌃⌘←", also: "resize smaller") { self.stage.grow(-1, 0) },
                Command("arrow.down.to.line", "Taller", "⌃⌘↓", also: "resize bigger") { self.stage.grow(0, 1) }, Command("arrow.up.to.line", "Shorter", "⌃⌘↑", also: "resize smaller") { self.stage.grow(0, -1) },
                Command("arrow.left.arrow.right", "Swap With the Part on the Right", "⇧⌥⌘→", also: "move") { self.swap(1, 0) }, Command("arrow.left.arrow.right", "Swap With the Part on the Left", "⇧⌥⌘←", also: "move") { self.swap(-1, 0) },
                Command("arrow.up.arrow.down", "Swap With the Part Below", "⇧⌥⌘↓", also: "move") { self.swap(0, 1) }, Command("arrow.up.arrow.down", "Swap With the Part Above", "⇧⌥⌘↑", also: "move") { self.swap(0, -1) },
            ]
        }
        if t.isSplit { c.append(Command("rectangle.portrait.and.arrow.right", "Move Out of Split", also: "own tab break") { self.takeOut(id) { self.select(tab: $0) } }) }
        c.append(Command("xmark", "End Session “\(s.name)”", "⌘W", also: "quit kill stop close") { self.end([id]) })
        return c
    }

    func tabCommands(_ t: Item) -> [Command] {
        let l = world.layout
        guard let space = l.space(of: t.id) else { return [] }
        let group = l.group(of: t.id)
        var c = privateCommands(t) + [Command("paintpalette", "Tab Colour…", also: "color", page: colours("Colour for this tab", t.color, none: true) { Service.edit("set", ["id": t.id, "color": $0]) })]
        c += [
            Command("bell.slash", "Mute Tab…", also: "silence quiet", page: mutePage(t.id, "Tab", t.mute)),
            Command("arrow.up", "Move Tab Up", "⌃⇧⌘↑", also: "reorder") { self.shift(t, -1) }, Command("arrow.down", "Move Tab Down", "⌃⇧⌘↓", also: "reorder") { self.shift(t, 1) },
        ]
        if t.isSplit {
            c += [
                Command("pencil", "Rename Split…", page: rename(t)),
                Command("equal.square", "Make Parts the Same Size", also: "even equalize") { Service.edit("even", ["id": t.id]) },
                Command("folder.badge.gearshape", "Turn Split into a Group", also: "tabs separate") { Service.edit("split_to_group", ["id": t.id]) },
            ]
        }
        c.append(Command("folder", "Move to Group…", also: "new group", page: groupPage(t, space)))
        if let group {
            c.append(Command("folder.badge.minus", "Take Out of “\(group.name)”") {
                Service.edit("move", ["id": t.id, "space": space.id, "at": (space.items.firstIndex { $0.id == group.id } ?? 0) + 1])
            })
        }
        c.append(Command("arrow.right.square", "Send Tab to Space…", also: "move", page: spacePage(t, space)))
        if t.isSplit { c.append(Command("xmark.square", "End All \(t.sessions.count) in This Split…", "⇧⌘W", also: "quit kill close") { self.end(t.sessions) }) }
        return c
    }

    func groupCommands(_ g: Item) -> [Command] {
        guard let space = world.layout.space(of: g.id) else { return [] }
        var c = [
            Command("pencil", "Rename Group…", page: rename(g)),
            Command("paintpalette", "Group Colour…", also: "color", page: colours("Colour for “\(g.name)”", g.color, none: true) { Service.edit("set", ["id": g.id, "color": $0]) }),
            Command(g.collapsed ? "folder" : "folder.fill", g.collapsed ? "Unfold “\(g.name)”" : "Fold “\(g.name)”", also: "collapse open close expand") { Service.edit("set", ["id": g.id, "collapsed": !g.collapsed]) },
            Command("bell.slash", "Mute Group…", also: "silence quiet", page: mutePage(g.id, "Group", g.mute)),
            Command("arrow.up", "Move Group Up", also: "reorder") { self.shift(g, -1) }, Command("arrow.down", "Move Group Down", also: "reorder") { self.shift(g, 1) },
            Command("arrow.right.square", "Send Group to Space…", also: "move", page: spacePage(g, space)),
            Command("folder.badge.minus", "Ungroup “\(g.name)”", also: "delete remove") { Service.edit("ungroup", ["id": g.id]) },
        ]
        if g.sessions.count > 1 { c.insert(Command("rectangle.split.2x1", "Show Group as a Split", also: "side by side") { Service.edit("group_to_split", ["id": g.id]) }, at: 2) }
        if !g.sessions.isEmpty { c.append(Command("xmark.square", "End All in “\(g.name)”…", also: "quit kill close") { self.end(g.sessions) }) }
        return c
    }

    func spaceCommands(_ s: Space) -> [Command] {
        let i = world.layout.spaces.firstIndex { $0.id == s.id } ?? 0
        func set(_ k: String, _ v: String) { Service.edit("set", ["id": s.id, k: v]) }
        var c = [
            Command("pencil", "Rename Space…", page: rename(s)),
            Command("paintpalette", "Space Colour…", also: "color theme", page: colours("Colour for “\(s.name)”", s.color, none: false) { set("color", $0) }),
            Command("face.smiling", "Space Icon…", also: "emoji picture image symbol", page: icons { set("icon", $0) }),
            Command("bell.slash", "Mute Space…", also: "silence quiet", page: mutePage(s.id, "Space", s.mute)),
            Command("folder", "Space Folder…", also: "default directory", page: folders.page("Folder new sessions start from", home: s.folder) { set("folder", $0.path) }),
            Command("person.crop.square", "Space Profile…", also: "variables environment account env", page: profile(s)),
            Command("folder.badge.plus", "New Empty Group…", page: .ask("Name of the group", verb: "Create") { Service.edit("add_group", ["space": s.id, "name": $0]) }),
        ]
        if !s.folder.isEmpty { c.insert(Command("folder.badge.minus", "No Folder for This Space", also: "clear remove default directory none") { set("folder", "") }, at: 5) }
        if i > 0 { c.append(Command("arrow.left", "Move Space Left") { Service.edit("move_space", ["id": s.id, "to": i - 1]) }) }
        if i < world.layout.shown.count - 1 { c.append(Command("arrow.right", "Move Space Right") { Service.edit("move_space", ["id": s.id, "to": i + 1]) }) }
        if world.layout.shown.count > 1 { c.append(Command("trash", "Delete Space, Keep Its Sessions…", also: "remove") { self.delete(s) }) }
        if !s.sessions.isEmpty { c.append(Command("xmark.square", "End All in “\(s.name)”…", also: "quit kill close") { self.end(s.sessions) }) }
        return c
    }

    // MARK: pages

    func newPage(_ agent: Agent? = nil) -> Page {
        let s = current, where_ = ["space": s?.id].compactMapValues { $0 }
        return start("Folder", home: s?.folder ?? "", agent) { self.start($0, $1, where_) }
    }

    private func start(_ placeholder: String, home: String, _ agent: Agent?, _ done: @escaping (Folder, Agent) -> Void) -> Page {
        var a = agent ?? Agent(rawValue: Controller.defaults.string(forKey: "agent") ?? "") ?? .claude
        let p = folders.page(placeholder, home: home) { done($0, a) }
        p.chips = Agent.allCases.map(\.title)
        p.chip = Agent.allCases.firstIndex(of: a)!
        p.onChip = {
            a = Agent.allCases[$0]
            Controller.defaults.set(a.rawValue, forKey: "agent")
        }
        p.hint = "⇥ program   → open folder   ⏎ start"
        return p
    }

    private func splitPage(_ id: Int) -> Page {
        Page.list("Split with") { [self] in
            guard let s = session(id) else { return [] }
            let new = Agent.allCases.map { a in Entry(a.badge(20), "New \(a.title)", s.folder, .run { self.split(id, down: false, a) }) }
            let other = Entry(NSImage(systemSymbolName: "folder", accessibilityDescription: nil), "New in Another Folder…", .page(start("Folder", home: current?.folder ?? "", nil) { self.start($0, $1, ["split": id]) }))
            let mine = world.layout.tab(with: id)?.sessions ?? []
            return new + [other] + world.sessions.filter { !mine.contains($0.id) }.map { x in
                Entry(x.kind.badge(20), x.name, x.detail, .run { Service.edit("join", ["session": x.id, "with": id, "down": false]) { _ in self.select(session: id) } })
            }
        }
    }

    func rename(_ i: Item) -> Page {
        .ask(i.group ? "Name of the group" : "Name of the split", i.name, verb: "Rename to", empty: i.group ? nil : "Name it after its sessions") { Service.edit("set", ["id": i.id, "name": $0]) }
    }

    func rename(_ s: Space) -> Page { .ask("Name of the space", s.name, verb: "Rename to") { Service.edit("set", ["id": s.id, "name": $0]) } }

    func renameSession(_ id: Int) -> Page {
        .ask("Name of the session", session(id)?.name ?? "", verb: "Rename to", empty: "Name it after its folder") { Service.change(["rename", String(id), $0]) }
    }

    func colours(_ title: String, _ now: String, none: Bool, _ done: @escaping (String) -> Void) -> Page {
        let p = Page(title) { q in
            var all = Tint.names.map { n in Entry(Tint.swatch(Tint.color(n)), n.capitalized, n == now ? "now" : "", .run { done(n) }) }
            if none { all.insert(Entry(Tint.swatch(nil), "None", now.isEmpty ? "now" : "", .run { done("") }), at: 0) }
            let hex = q.trimmingCharacters(in: .whitespaces)
            if !Tint.names.contains(hex), let c = Tint.color(hex) {
                let h = "#" + hex.replacingOccurrences(of: "#", with: "").lowercased()
                return [Entry(Tint.swatch(c), h, .run { done(h) })]
            }
            return Entry.filter(q, all)
        }
        p.hint = "or type a colour such as #ff8800   ⏎ choose"
        return p
    }

    func icons(_ done: @escaping (String) -> Void) -> Page {
        let color = tint
        let p = Page("Icon") { q in
            let t = q.trimmingCharacters(in: .whitespaces)
            var all = Entry.filter(q, Icon.common.map { s, n in Entry(Icon.image(s, 18, color), n, s, .run { done(s) }) })
            if !t.isEmpty, t.count <= 2, !t.allSatisfy(\.isASCII) { all.insert(Entry(Icon.image(t, 18, color), "Use \(t)", .run { done(t) }), at: 0) }
            let exact = t.lowercased()
            if exact.count > 1, !Icon.common.contains(where: { $0.0 == exact }), NSImage(systemSymbolName: exact, accessibilityDescription: nil) != nil {
                all.insert(Entry(Icon.image(exact, 18, color), exact, "SF Symbol", .run { done(exact) }), at: 0)
            }
            all += Entry.filter(q, [Entry(NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil), "Your Own Picture…", also: "custom image file", .run { self.picture(done) })])
            return all
        }
        p.hint = "or type an emoji (⌃⌘Space) or a symbol's name   ⏎ choose"
        return p
    }

    private func picture(_ done: @escaping (String) -> Void) {
        let o = NSOpenPanel()
        o.allowedContentTypes = [.image]
        o.begin { r in
            guard r == .OK, let url = o.url, let i = NSImage(contentsOf: url), i.size.width > 0 else { return }
            // A small copy, so the original can move.
            let z = 128
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: z, pixelsHigh: z, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let k = max(CGFloat(z) / i.size.width, CGFloat(z) / i.size.height), w = i.size.width * k, h = i.size.height * k
            i.draw(in: NSRect(x: (CGFloat(z) - w) / 2, y: (CGFloat(z) - h) / 2, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
            let name = UUID().uuidString + ".png"
            do {
                try FileManager.default.createDirectory(atPath: Icon.folder, withIntermediateDirectories: true)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Icon.folder + "/" + name))
                done("file:" + name)
            } catch { NSAlert(error: error).runModal() }
        }
    }

    /// Variables for the space's new sessions, such as another account's CLAUDE_CONFIG_DIR.
    private func profile(_ s: Space) -> Page {
        let p = Page("Variable, as NAME=value") { q in
            let have = s.env.sorted { $0.key < $1.key }.map { k, v in
                Entry(NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil), "Remove \(k)", v, .run { Service.edit("env", ["id": s.id, "key": k, "value": ""]) })
            }
            let part = q.split(separator: "=", maxSplits: 1).map(String.init)
            if part.count == 2 {
                let k = part[0].trimmingCharacters(in: .whitespaces), v = (part[1] as NSString).expandingTildeInPath
                return [Entry(NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil), "Set \(k)", v, .run { Service.edit("env", ["id": s.id, "key": k, "value": v]) })]
            }
            return Entry.filter(q, have)
        }
        p.hint = "e.g. CLAUDE_CONFIG_DIR=~/.claude-work, for new sessions here"
        return p
    }

    func newSpace() -> Page {
        .ask("Name of the new space", verb: "Create") { name in
            self.make(name) { id in
                self.palette.open(self.icons { Service.edit("set", ["id": id, "icon": $0]) }, over: self.window)
            }
        }
    }

    private func groupPage(_ t: Item, _ s: Space) -> Page {
        let groups = s.items.filter { $0.group && !$0.tabs.contains(t) }
        return Page("Group, or a name for a new one") { q in
            let name = q.trimmingCharacters(in: .whitespaces)
            let have = groups.map { g in Entry(NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil), g.name, "\(g.sessions.count)", .run { Service.edit("move", ["id": t.id, "space": s.id, "group": g.id]) }) }
            return Entry.filter(q, have) + [Entry(NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil), name.isEmpty ? "New Group" : "New Group “\(name)”", .run { Service.edit("group", ["tabs": [t.id], "name": name]) })]
        }
    }

    private func spacePage(_ i: Item, _ from: Space) -> Page {
        Page.list("Send to space") { [self] in world.layout.shown.filter { $0.id != from.id }.map { s in Entry(Icon.image(s.icon, 18, Tint.color(s.color) ?? .white), s.name, .run { self.send(i.id, to: s.id) }) } }
    }

    // MARK: ending

    /// Asks first if a program would be stopped; an idle shell just goes.
    func end(_ ids: [Int]) {
        let all = ids.compactMap(session), busy = all.filter(\.busy)
        guard !all.isEmpty, may(ids) else { return }
        let go = { Service.change(["kill"] + all.map { String($0.id) }) }
        if busy.isEmpty || !world.layout.on("confirm") { return go() }
        let a = NSAlert()
        a.messageText = all.count == 1 ? "End “\(all[0].name)”?" : "End \(all.count) sessions?"
        a.informativeText = (all.count == 1 ? "\(all[0].label) is stopped" : "These programs are stopped:\n\n" + busy.prefix(12).map { "• \($0.name) — \($0.label)" + (($0.doing == .working) ? ", working right now" : "") }.joined(separator: "\n") + (busy.count > 12 ? "\n…and \(busy.count - 12) more" : ""))
            + (all.count == 1 ? (all[0].doing == .working ? ". It is working right now." : ".") : "")
        a.addButton(withTitle: all.count == 1 ? "End Session" : "End \(all.count) Sessions").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        if all.count > 1, all.count == world.sessions.count { a.window.identifier = Controller.ending }
        // Where the person is: the main window may be behind another app.
        let host: NSWindow = quick.isKeyWindow ? quick : window
        if host.isVisible { a.beginSheetModal(for: host) { if $0 == .alertFirstButtonReturn { go() } } } else {
            NSApp.activate()
            if a.runModal() == .alertFirstButtonReturn { go() }
        }
    }

    private func delete(_ s: Space) {
        let i = world.layout.spaces.firstIndex { $0.id == s.id } ?? 0
        let to = world.layout.shown[i == 0 ? 1 : i - 1].name
        let a = NSAlert()
        a.messageText = "Delete the space “\(s.name)”?"
        a.informativeText = "Nothing is stopped: its \(s.sessions.count) sessions move to “\(to)”. Its colour, icon, folder and profile are lost."
        a.addButton(withTitle: "Delete Space").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Service.edit("delete_space", ["id": s.id]) } }
    }
}

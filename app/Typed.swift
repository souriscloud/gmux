import AppKit

/// Commands written out in ⌘K: `claude ~/work/x`, `split codex hive`, `send lab`.
struct Verb {
    let names: [String], usage: String, help: String
    let make: (String) -> [Entry]
}

extension Controller {
    private func icon(_ s: String) -> NSImage? { NSImage(systemSymbolName: s, accessibilityDescription: nil) }

    /// What a written line means, best first; empty if it is only a search.
    func typed(_ line: String) -> [Entry] {
        let q = line.replacingOccurrences(of: "^\\s+", with: "", options: .regularExpression)
        if q.hasPrefix("~") || q.hasPrefix("/") { return byPath(q) }
        if q == "?" || q.lowercased() == "help" { return help("") }
        let part = q.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let word = part.first?.lowercased(), let verb = verbs().first(where: { $0.names.contains(word) }) else { return [] }
        if part.count < 2 { return Agent.word(word) != nil && word.count > 2 ? verb.make("") : [Entry(icon("text.cursor"), verb.usage, verb.help, .fill(word + " "))] }
        return verb.make(part[1].trimmingCharacters(in: .whitespaces))
    }

    func help(_ q: String) -> [Entry] {
        Entry.filter(q, verbs().map { Entry(icon("text.cursor"), $0.usage, $0.help, also: $0.names.joined(separator: " "), .fill($0.names[0] + " ")) }
            + [Entry(icon("folder"), "~/any/folder", "start something there", .fill("~/"))])
    }

    private func byPath(_ q: String) -> [Entry] {
        let found = Folder.complete(q)
        guard let first = found.first else { return [] }
        let like = Agent(rawValue: Controller.defaults.string(forKey: "agent") ?? "") ?? .claude
        let agents = [like] + Agent.allCases.filter { $0 != like }
        return agents.map { starter($0, first, "", [:]) } + found.dropFirst().prefix(20).map { starter(like, $0, "", [:]) }
    }

    private func starter(_ a: Agent, _ f: Folder, _ words: String, _ place: [String: Any], _ to: String = "", task: String = "") -> Entry {
        var p = place
        if p.isEmpty, let s = current { p["space"] = s.id }
        let where_ = place["split"] == nil ? "" : place["down"] as? Bool == true ? " below" : " to the right"
        var e = Entry(a.badge(20), "\(a.title) in \(f.name)\(where_)\(to)" + (task.isEmpty ? "" : ": \(task)"), (f.shown as NSString).deletingLastPathComponent, .run { self.start(f, a, p, task: task) })
        e.complete = words + f.shown + "/"
        return e
    }

    /// `[agent] [folder] [@space][: task]`
    private func starts(_ rest: String, _ agent: Agent?, _ words: String, _ place: [String: Any]) -> [Entry] {
        var (rest, agent, words, place, to) = (rest, agent, words, place, "")
        if agent == nil {
            let part = rest.split(separator: " ", maxSplits: 1).map(String.init)
            if let w = part.first, let a = Agent.word(w.lowercased()) {
                agent = a
                rest = part.count > 1 ? part[1] : ""
                words += w + " "
            }
        }
        // What it should do first, for one that takes a task.
        var task = ""
        if let a = agent, a != .shell, let cut = rest.range(of: "(^|[^ ]): ", options: .regularExpression) {
            task = rest[cut.upperBound...].trimmingCharacters(in: .whitespaces)
            rest = rest[..<rest.index(cut.upperBound, offsetBy: -2)].trimmingCharacters(in: .whitespaces)
        }
        if let at = rest.range(of: "(^| )@\\S*$", options: .regularExpression) {
            let name = rest[at].trimmingCharacters(in: .whitespaces).dropFirst()
            rest = String(rest[..<at.lowerBound])
            let fit = world.layout.shown.filter { name.isEmpty || Folder.score([Folder.key(String(name))], Folder.key($0.name), []) != nil }
            guard let s = fit.first else { return [] }
            place["space"] = s.id
            to = " @ \(s.name)"
        }
        var all: [Folder]
        if rest.hasPrefix("~") || rest.hasPrefix("/") { all = Folder.complete(rest) } else if !rest.isEmpty { all = Folder.search(rest, in: folders.all) } else {
            all = [focused.flatMap(session).map { Folder($0.cwd) }, current.flatMap { $0.folder.isEmpty ? nil : Folder($0.folder) }].compactMap { $0 } + folders.all
            var seen = Set<String>()
            all = all.filter { seen.insert($0.path).inserted }
        }
        return all.prefix(30).map { starter(agent ?? .shell, $0, words, place, to, task: task) }
    }

    private func sessions(_ q: String, _ verb: String, but: [Int] = [], _ f: @escaping (Session) -> Void) -> [Entry] {
        Entry.filter(q, world.sessions.filter { !but.contains($0.id) }.map { s in Entry(s.kind.badge(20), "\(verb) \(s.name)", s.detail, .run { f(s) }) })
    }

    private func run(_ c: [Command], _ q: String) -> [Entry] { Entry.filter(q, c.map { Entry($0.icon, $0.title, keys: $0.keys, also: $0.also, $0.action) }) }

    private func verbs() -> [Verb] {
        let l = world.layout, t = tab, s = current, f = focused
        var all = Agent.allCases.map { a in
            Verb(names: a.words, usage: "\(a.words[0]) [folder or path] [@space]" + (a == .shell ? "" : ": [task]"), help: "start \(a.title)") { self.starts($0, a, a.words[0] + " ", [:]) }
        }
        func side(_ names: [String], _ down: Bool, _ help: String) -> Verb {
            Verb(names: names, usage: "\(names[0]) [agent] [folder or path]", help: help) { f == nil ? [] : self.starts($0, nil, names[0] + " ", ["split": f!, "down": down]) }
        }
        all += [
            side(["split", "right"], false, "start something to the right"), side(["down", "below"], true, "start something below"),
            Verb(names: ["go", "to"], usage: "go [session]", help: "switch to a session") { self.sessions($0, "Go to") { self.select(session: $0.id) } },
            Verb(names: ["space"], usage: "space [name]", help: "switch to a space, or make one") { q in
                Entry.filter(q, l.shown.map { x in Entry(Icon.image(x.icon, 18, Tint.color(x.color) ?? .white), "Go to \(x.name)", .run { self.go(x.id) }) })
                    + (q.isEmpty ? [] : [Entry(self.icon("plus"), "New Space “\(q)”", .run { self.make(q) })])
            },
            Verb(names: ["send", "move"], usage: "send [space]", help: "send this tab to a space") { q in
                guard let t else { return [] }
                return Entry.filter(q, l.shown.filter { $0.id != s?.id }.map { x in Entry(Icon.image(x.icon, 18, Tint.color(x.color) ?? .white), "Send “\(self.title(t))” to \(x.name)", .run { self.send(t.id, to: x.id) }) })
            },
            Verb(names: ["group"], usage: "group [name]", help: "put this tab in a group") { q in
                guard let t, let s else { return [] }
                let have = s.items.filter { $0.group && !$0.tabs.contains(t) }.map { g in Entry(self.icon("folder.fill"), "Into \(g.name)", .run { Service.edit("move", ["id": t.id, "space": s.id, "group": g.id]) }) }
                return Entry.filter(q, have) + [Entry(self.icon("folder.badge.plus"), q.isEmpty ? "New Group" : "New Group “\(q)”", .run { Service.edit("group", ["tabs": [t.id], "name": q]) })]
            },
            Verb(names: ["join", "with"], usage: "join [session]", help: "show a session next to this one") { q in
                guard let f else { return [] }
                let mine = t?.sessions ?? [f]
                return self.sessions(q, "Join", but: mine) { x in Service.edit("join", ["session": x.id, "with": f, "down": false]) }
            },
            Verb(names: ["size"], usage: "size [percent]", help: "how much of its split this part takes") { q in
                guard let p = Int(q.replacingOccurrences(of: "%", with: "")), (8...92).contains(p) else { return [] }
                return [Entry(self.icon("arrow.left.and.right"), "Make this part \(p)%", .run { self.stage.take(p) })]
            },
            Verb(names: ["rename", "name"], usage: "rename [split, group, space] [name]", help: "name the session or what it is in") { q in
                self.scoped(q, [("session", f, { Service.change(["rename", String($0), $1]) }), ("split", t?.isSplit == true ? t?.id : nil, self.naming), ("group", l.group(of: t?.id)?.id, self.naming), ("space", s?.id, self.naming)]) { what, name, done in
                    name.isEmpty ? [] : [Entry(self.icon("pencil"), "Name the \(what) “\(name)”", .run { done(name) })]
                }
            },
            Verb(names: ["color", "colour"], usage: "color [group, space] [name or #rrggbb]", help: "colour this tab or what it is in") { q in
                self.scoped(q, [("tab", t?.id, self.colouring), ("group", l.group(of: t?.id)?.id, self.colouring), ("space", s?.id, self.colouring)], all: false) { what, name, done in self.paint(name, what.capitalized, done) }
            },
            Verb(names: ["tint"], usage: "tint [name or #rrggbb]", help: "colour this space") { q in s.map { s in self.paint(q, "Space") { Service.edit("set", ["id": s.id, "color": $0]) } } ?? [] },
            Verb(names: ["icon"], usage: "icon [emoji or symbol]", help: "icon of this space") { q in s.map { s in self.icons { Service.edit("set", ["id": s.id, "icon": $0]) }.entries(q) } ?? [] },
            Verb(names: ["mute"], usage: "mute [tab, group, space] [finished, all, off]", help: "quieten the signs") { q in
                Entry.filter(q, (t.map { self.muting($0.id, "Tab", $0.mute) } ?? []) + (l.group(of: t?.id).map { self.muting($0.id, "Group", $0.mute) } ?? []) + (s.map { self.muting($0.id, "Space", $0.mute) } ?? []))
            },
            Verb(names: ["end", "kill", "quit"], usage: "end [session, group, space, all]", help: "end sessions") { q in
                let c = (t.map(self.tabCommands) ?? []) + (l.group(of: t?.id).map(self.groupCommands) ?? []) + (s.map(self.spaceCommands) ?? []) + self.others()
                return Entry.filter(q, self.run(c.filter { $0.title.hasPrefix("End") }, "") + self.sessions("", "End") { self.end([$0.id]) })
            },
            Verb(names: ["tell", "say"], usage: "tell [session] [text]", help: "type into a session without going there") { q in
                let part = q.split(separator: " ", maxSplits: 1).map(String.init)
                let names = self.world.sessions.filter { part.isEmpty || $0.name.lowercased().hasPrefix(part[0].lowercased()) }
                guard part.count == 2 else { return names.map { x in Entry(x.kind.badge(20), "Tell \(x.name) …", x.detail, .fill("tell \(x.name) ")) } }
                return names.map { x in Entry(x.kind.badge(20), "Tell \(x.name): \(part[1])", x.doing.blocked ? x.doing.words + ", so not now" : "", .run { Service.change(["send", String(x.id), part[1]]) }) }
            },
            Verb(names: ["find", "search"], usage: "find [text]", help: "look for text in every session") { self.finding($0) },
            Verb(names: ["set", "option"], usage: "set [feature]", help: "switch features on and off") { Entry.filter($0, self.options()) },
        ]
        return all
    }

    private func naming(_ id: Int, _ n: String) { Service.edit("set", ["id": id, "name": n]) }
    private func colouring(_ id: Int, _ c: String) { Service.edit("set", ["id": id, "color": c]) }

    /// `group Shop` means the group; `Shop` the first that is there, and with `all` the others below.
    private func scoped(_ q: String, _ all: [(String, Int?, (Int, String) -> Void)], all every: Bool = true, _ make: (String, String, @escaping (String) -> Void) -> [Entry]) -> [Entry] {
        let have = all.compactMap { n, id, f in id.map { id in (n, { (s: String) in f(id, s) }) } }
        let part = q.split(separator: " ", maxSplits: 1).map(String.init)
        let named = part.first.flatMap { p in have.first { $0.0 == p.lowercased() } }.map { make($0.0, part.count > 1 ? part[1] : "", $0.1) } ?? []
        return named + (named.isEmpty || every ? (every ? have : Array(have.prefix(1))).flatMap { make($0.0, q, $0.1) } : [])
    }

    /// Asked in the background; the list fills when the answer is there.
    private func finding(_ q: String) -> [Entry] {
        guard !q.isEmpty else { return [] }
        if found.text != q {
            found = (q, nil)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.12) {
                guard DispatchQueue.main.sync(execute: { self.found.text == q }) else { return }
                let r = Service.run(["find", q])
                let lines = r.code == 0 ? r.out.split(separator: "\n").compactMap { l -> (Int, String)? in
                    let p = l.split(separator: "\t", maxSplits: 1).map(String.init)
                    return p.count == 2 ? Int(p[0]).map { ($0, p[1]) } : nil
                } : []
                DispatchQueue.main.async {
                    guard self.found.text == q else { return }
                    self.found.lines = lines
                    self.palette.reload(keep: true)
                }
            }
        }
        guard var lines = found.lines else { return [Entry(icon("magnifyingglass"), "Looking for “\(q)”…", .fill("find " + q))] }
        lines.removeAll { session($0.0)?.hidden ?? false }
        if lines.isEmpty { return [Entry(icon("magnifyingglass"), "“\(q)” is in no session", .fill("find " + q))] }
        return lines.compactMap { id, line in session(id).map { s in Entry(s.kind.badge(20), line, s.name, .run {
            self.select(session: id)
            self.stage.find(q)
        }) } }
    }

    private func paint(_ q: String, _ what: String, _ done: @escaping (String) -> Void) -> [Entry] { colours("", "", none: what == "Tab", done).entries(q) }
}

extension Agent {
    var words: [String] { [["claude", "c"], ["codex", "x"], ["cursor", "cu"], ["agy", "antigravity", "a"], ["shell", "sh"]][Agent.allCases.firstIndex(of: self)!] }
    static func word(_ w: String) -> Agent? { allCases.first { $0.words.contains(w) } }
}

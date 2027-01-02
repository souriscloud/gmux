import AppKit
import os

/// What programs may do with the window: `gmux app …` connects here and gets
/// one answer in JSON. It goes through the same functions as mouse and ⌘K.
extension Controller {
    struct Refused: Error { let why: String; init(_ w: String) { why = w } }

    /// Never tapped by a program: these ask the person for a decision that is
    /// about programs.
    static let personal = NSUserInterfaceItemIdentifier("for the person")
    static let answering = "Agents may answer for you", stopping = "Agents may end everything"
    /// Of dialogs that end every session: not to be confirmed from inside one.
    static let ending = NSUserInterfaceItemIdentifier("ends everything")
    static let notFromHere = "this would end every session, and it comes from one of them; that is for the person. They can allow it in gmux: Settings, " + stopping

    /// Whether these may be ended by whoever asks right now. As `inside` in
    /// the service, against accidents.
    func may(_ ids: [Int]) -> Bool {
        guard inside, !world.layout.on("agents_end"), world.sessions.count > 1, Set(ids).isSuperset(of: world.sessions.map(\.id)) else { return true }
        refusal = Controller.notFromHere
        return false
    }

    private func isInside(_ pid: Int32) -> Bool {
        let all = Set(world.sessions.map(\.pid))
        var p = pid
        for _ in 0..<64 where p > 1 {
            if all.contains(p) { return true }
            var i = proc_bsdinfo()
            let z = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &i, z) == z else { return false }
            p = Int32(i.pbi_ppid)
        }
        return false
    }

    func listen() {
        // One after the other; a program that hangs has a thread of its own.
        let path = (Service.socketPath as NSString).deletingPathExtension + ".app.sock"
        Thread.detachNewThread { [weak self] in
            let door = Controller.door(path)
            guard door >= 0 else { return NSLog("gmux: no control socket: %s", strerror(errno)) }
            while true {
                let c = accept(door, nil, nil)
                if c < 0 {
                    if errno != EINTR { Thread.sleep(forTimeInterval: 0.2) }
                    continue
                }
                var (u, g) = (uid_t(0), gid_t(0))
                guard getpeereid(c, &u, &g) == 0, u == getuid() else { close(c); continue }
                Thread.detachNewThread { [weak self] in
                    autoreleasepool { self?.serve(c) }
                    close(c)
                }
            }
        }
    }

    private static func door(_ path: String) -> Int32 {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let p = Array(path.utf8)
        guard p.count < MemoryLayout.size(ofValue: a.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: p) }
        // The folder is the service's, which may only just be starting.
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        // The newest app has it.
        unlink(path)
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0, chmod(path, 0o600) == 0, Darwin.listen(s, 16) == 0 else { let e = errno; close(s); errno = e; return -1 }
        return s
    }

    private func serve(_ c: Int32) {
        var limit = timeval(tv_sec: 5, tv_usec: 0), one: Int32 = 1
        for o in [SO_RCVTIMEO, SO_SNDTIMEO] { setsockopt(c, SOL_SOCKET, o, &limit, socklen_t(MemoryLayout<timeval>.size)) }
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        func take(_ n: Int) -> Data? {
            var d = Data(count: n), got = 0
            while got < n {
                let r = d.withUnsafeMutableBytes { read(c, $0.baseAddress! + got, n - got) }
                if r <= 0 { return nil }
                got += r
            }
            return d
        }
        guard let head = take(5) else { return }
        let len = head[1...].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard head[0] == 1, len > 0, len < 1 << 20, let body = take(len) else { return }
        let args = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["args"] as? [String] ?? []
        var peer: pid_t = 0, room = socklen_t(4)
        getsockopt(c, SOL_LOCAL, LOCAL_PEERPID, &peer, &room)
        let who = peer
        let done = DispatchSemaphore(value: 0), box = OSAllocatedUnfairLock<Data>(initialState: Data(#"{"value":{"pending":true}}"#.utf8))
        // Not through the main queue: that stands still while a dialog is open.
        RunLoop.main.perform(inModes: [.common]) { [self] in
            let r: [String: Any]
            let was = inside
            (inside, refusal) = (isInside(who), nil)
            defer { inside = was }
            do {
                let v = try control(args)
                if let refusal { throw Refused(refusal) }
                r = ["value": v]
            } catch { r = ["error": (error as? Refused)?.why ?? error.localizedDescription] }
            let d = (try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys])) ?? Data(#"{"error":"no answer"}"#.utf8)
            box.withLock { $0 = d }
            done.signal()
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        // What opens a dialog comes back only when that is answered.
        _ = done.wait(timeout: .now() + 3)
        let out = box.withLock { $0 }
        var frame = Data([10])
        withUnsafeBytes(of: UInt32(out.count).littleEndian) { frame.append(contentsOf: $0) }
        frame.append(out)
        while !frame.isEmpty {
            let n = frame.withUnsafeBytes { write(c, $0.baseAddress!, $0.count) }
            if n <= 0 { return }
            frame.removeFirst(n)
        }
    }

    // MARK: what there is

    private func control(_ args: [String]) throws -> Any {
        let rest = Array(args.dropFirst()), first = rest.first
        func need(_ what: String) throws -> String { if let f = first { return f }; throw Refused(what) }
        func turn(_ now: Bool) throws -> Bool {
            switch first {
            case nil: return !now
            case "on": return true
            case "off": return false
            default: throw Refused("on or off")
            }
        }
        switch args.first ?? "state" {
        case "state": return situation()
        case "select": select(session: try known(try need("which session?")).id)
        case "show": present(try first.map { try known($0).id })
        case "hide": window.performClose(nil)
        case "space":
            let key = try need("which space?")
            guard let s = world.layout.shown.first(where: { String($0.id) == key }) ?? world.layout.shown.first(where: { $0.name.lowercased() == key.lowercased() }) else { throw Refused("no space \(key)") }
            go(s.id)
        case "frame":
            let n = rest.compactMap(Double.init)
            guard n.count == 4, n.allSatisfy({ $0.isFinite && abs($0) < 100_000 }), n[2] >= 100, n[3] >= 100 else { throw Refused("frame needs x, y, width and height, from the top left of the main screen") }
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            window.setFrame(NSRect(x: n[0], y: top - n[1] - n[3], width: n[2], height: n[3]), display: true)
        case "sidebar":
            if let i = (window.contentViewController as? NSSplitViewController)?.splitViewItems.first { i.animator().isCollapsed = !(try turn(!i.isCollapsed)) }
        case "overview": if try turn(overview.isOpen) != overview.isOpen { toggleOverview() }
        case "zoom": stage.zoomed = try turn(stage.zoomed)
        case "fullscreen": if try turn(window.styleMask.contains(.fullScreen)) != window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        case "commands": return try walk(rest, do: false)
        case "run":
            guard first != nil else { throw Refused("run what? `gmux app commands` lists it") }
            return try walk(rest, do: true)
        case "dialog":
            guard let d = dialog() else { throw Refused("no dialog is open") }
            guard let name = first else { return describe(d) }
            if d.identifier == Controller.personal { throw Refused("this one is for the person to answer") }
            guard let b = parts(d).compactMap({ $0 as? NSButton }).first(where: { Controller.plain($0.title) == Controller.plain(name) }) else { throw Refused("it has no button \(name)") }
            if d.identifier == Controller.ending, inside, !world.layout.on("agents_end"), Controller.plain(name) != "cancel" { throw Refused(Controller.notFromHere) }
            b.performClick(nil)
        case let x: throw Refused("no command \(x); there are state, select, show, hide, space, frame, sidebar, overview, zoom, fullscreen, commands, run and dialog")
        }
        return ["done": true]
    }

    private func known(_ key: String) throws -> Session {
        if let s = world.sessions.first(where: { String($0.id) == key }) { return s }
        let all = world.sessions.filter { $0.name == key }
        if all.count == 1 { return all[0] }
        throw Refused(all.isEmpty ? "no session \(key)" : "more than one session is called \(key), use its number")
    }

    private func situation() -> [String: Any] {
        let f = window.frame, top = NSScreen.screens.first?.frame.maxY ?? 0
        var r: [String: Any] = [
            "version": Updater.version, "connected": connected, "active": NSApp.isActive,
            "window": ["number": window.windowNumber, "visible": window.isVisible, "key": window.isKeyWindow, "minimized": window.isMiniaturized, "fullscreen": window.styleMask.contains(.fullScreen),
                       "x": f.minX, "y": top - f.maxY, "width": f.width, "height": f.height,
                       "sidebar": !((window.contentViewController as? NSSplitViewController)?.splitViewItems.first?.isCollapsed ?? true)] as [String: Any],
            "zoomed": stage.zoomed, "sessions": stage.visible.map(\.session), "update": String(describing: updater.phase),
        ]
        if let s = current { r["space"] = ["id": s.id, "name": s.name] as [String: Any] }
        if let t = tab { r["tab"] = t.id }
        if overview.isOpen { r["overview"] = overview.order.map { ["session": $0, "part": overview.part($0), "words": overview.said($0)] as [String: Any] } }
        if stage.locked { r["locked"] = true }
        if let s = focused { r["session"] = s }
        if let s = peek.session, peek.isVisible { r["small_window"] = s }
        if card.isVisible { r["card"] = ["session": card.session ?? 0, "words": card.words] as [String: Any] }
        if quick.isVisible, let s = quick.session { r["quick"] = s }
        if palette.window.isVisible { r["palette"] = palette.shown.map(\.title) }
        if info.isVisible { r["about"] = info.words }
        if manual.isVisible { r["help"] = manual.words }
        if let d = dialog() { r["dialog"] = describe(d) }
        return r
    }

    // MARK: ⌘K without the panel

    /// A title without what only looks nice, as a person would write it.
    private static func plain(_ t: String) -> String {
        t.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").filter { !"“”\"’'\u{202f}\u{a0}".contains($0) }.trimmingCharacters(in: .whitespaces)
    }

    private func list(_ e: [Entry]) -> [[String: Any]] {
        e.map {
            var r: [String: Any] = ["title": $0.title]
            if !$0.detail.isEmpty { r["detail"] = $0.detail }
            if !$0.keys.isEmpty { r["keys"] = $0.keys }
            if case .page = $0.action { r["more"] = true }
            return r
        }
    }

    /// Goes from page to page by the words given, as somebody who types them
    /// and presses Return; but only an exact title counts on the first.
    private func walk(_ words: [String], do act: Bool) throws -> Any {
        var page = commandPage()
        for (i, w) in words.enumerated() {
            let all = page.entries(""), found = page.entries(w)
            var hit = (all + found).first { Controller.plain($0.title) == Controller.plain(w) }
            if hit == nil {
                if i == 0 {
                    hit = typed(w).first { if case .fill = $0.action { false } else { true } }
                } else { hit = found.first }
            }
            guard let hit else {
                let near = found.prefix(5).map(\.title)
                throw Refused("nothing is called \(w)" + (near.isEmpty ? "" : "; perhaps " + near.joined(separator: ", ")))
            }
            let last = i == words.count - 1
            if case .page(let p) = hit.action { page = p; continue }
            guard last else { throw Refused("\(hit.title) has no choices") }
            guard act else { return list([hit]) }
            if [Controller.answering, Controller.stopping].contains(hit.title) { throw Refused("only the person can switch that") }
            switch hit.action {
            case .run(let f), .toggle(let f): f()
            case .fill, .page: throw Refused("\(hit.title): \(hit.detail)")
            }
            return ["done": hit.title]
        }
        if act { return ["choose": list(page.entries("")), "for": page.placeholder] as [String: Any] }
        return list(page.entries(""))
    }

    // MARK: dialogs

    private func dialog() -> NSWindow? { NSApp.modalWindow ?? window.attachedSheet ?? NSApp.windows.lazy.compactMap(\.attachedSheet).first }

    private func parts(_ w: NSWindow) -> [NSView] {
        func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
        return w.contentView.map(all) ?? []
    }

    private func describe(_ w: NSWindow) -> [String: Any] {
        let all = parts(w)
        return ["text": all.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }, "buttons": all.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }]
    }
}

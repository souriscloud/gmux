import AppKit
import GhosttyKit
import IOSurface

/// A number for what is on screen: samples the picture Ghostty last handed over.
private func pixels(_ contents: Any?) -> Int {
    guard let c = contents as AnyObject?, CFGetTypeID(c) == IOSurfaceGetTypeID() else { return 0 }
    let s = c as! IOSurfaceRef
    IOSurfaceLock(s, .readOnly, nil)
    defer { IOSurfaceUnlock(s, .readOnly, nil) }
    let (w, h, row) = (IOSurfaceGetWidth(s), IOSurfaceGetHeight(s), IOSurfaceGetBytesPerRow(s))
    let base = IOSurfaceGetBaseAddress(s), px = max(4, IOSurfaceGetBytesPerElement(s))
    var hash: UInt64 = 1469598103934665603
    var y = 0
    while y < h {
        let line = base + y * row
        var x = y % 5
        while x < w { hash = (hash ^ UInt64(line.loadUnaligned(fromByteOffset: x * px, as: UInt32.self))) &* 1099511628211; x += 5 }
        y += 4
    }
    return Int(truncatingIfNeeded: hash)
}

/// Something held over a view, without a hand.
final class Drop: NSObject, NSDraggingInfo {
    let draggingPasteboard = NSPasteboard(name: .init("gmux-test")), draggingLocation: NSPoint
    init(_ c: Cargo, _ at: NSPoint) {
        draggingLocation = at
        draggingPasteboard.declareTypes([.gmux], owner: nil)
        draggingPasteboard.setString(c.text, forType: .gmux)
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to _: NSPoint) {}
    func enumerateDraggingItems(options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass], searchOptions _: [NSPasteboard.ReadingOptionKey: Any], using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

/// Started with GMUX_TEST=<name>, in a window that stays in the background.
/// For pictures: looks as if it was in front, and leaves the Mac to its person.
final class Posed: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

extension Controller {
    /// Key press to new picture, and how long the main thread is held up.
    func measure() {
        guard let v = stage.current?.term, let layer = v.layer else { return }
        var stalls: [Double] = [], times: [Double] = []
        let lock = NSLock()
        var done = false
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInteractive
            while !done {
                let t = CACurrentMediaTime(), sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { sem.signal() }
                sem.wait()
                lock.withLock { stalls.append((CACurrentMediaTime() - t) * 1000) }
                usleep(1000)
            }
        }
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInteractive
            func picture() -> Int { pixels(layer.contents) }
            for _ in 0..<120 {
                let before = picture(), t = CACurrentMediaTime()
                DispatchQueue.main.async {
                    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: self.window.windowNumber,
                                             context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7)!
                    v.keyDown(with: e)
                }
                while picture() == before, CACurrentMediaTime() - t < 0.2 { usleep(100) }
                times.append((CACurrentMediaTime() - t) * 1000)
                usleep(UInt32.random(in: 25000...45000))
            }
            done = true
            func p(_ a: [Double], _ q: Double) -> String { String(format: "%.1f", a.sorted()[Int(Double(a.count - 1) * q)]) }
            lock.withLock {
                let line = "key→picture ms  median \(p(times, 0.5))  p95 \(p(times, 0.95))  max \(p(times, 1))   main thread held ms  p95 \(p(stalls, 0.95))  p99 \(p(stalls, 0.99))  max \(p(stalls, 1))\n"
                try? line.write(toFile: ProcessInfo.processInfo.environment["GMUX_OUT"] ?? "/dev/stdout", atomically: false, encoding: .utf8)
            }
            exit(0)
        }
    }

    /// Trackpad scrolling as it arrives from the system, 120 times a second:
    /// how many new pictures come out, and how evenly.
    func measureScroll() {
        guard let v = stage.current?.term, let layer = v.layer, let surface = v.surface else { return }
        ghostty_surface_mouse_pos(surface, 400, 300, GHOSTTY_MODS_NONE)
        Thread.detachNewThread {
            Thread.current.qualityOfService = .userInteractive
            func picture() -> Int { pixels(layer.contents) }
            var seen: [Double] = [], last = picture(), next = CACurrentMediaTime()
            let start = next, n = 240
            var sent = 0, lastSent = start, first = 0.0
            while CACurrentMediaTime() - start < 3.5 {
                let now = CACurrentMediaTime()
                if sent < n, now >= next {
                    let dy = sent < n / 2 ? 12.0 : -12.0
                    DispatchQueue.main.async { ghostty_surface_mouse_scroll(surface, 0, dy, 1) }
                    sent += 1
                    next += 1.0 / 120
                    lastSent = now
                }
                let p = picture()
                if p != last { last = p; seen.append(now); if first == 0 { first = now - start } }
                usleep(100)
            }
            let moving = seen.filter { $0 <= lastSent }, gaps = zip(moving.dropFirst(), moving).map { ($0 - $1) * 1000 }.sorted()
            func p(_ q: Double) -> String { gaps.isEmpty ? "-" : String(format: "%.0f", gaps[Int(Double(gaps.count - 1) * q)]) }
            let line = String(format: "scroll 2 s: %d pictures, first after %.0f ms, keeps moving %.0f ms after the finger stops; gap ms ", moving.count, first * 1000, ((seen.last ?? lastSent) - lastSent) * 1000) + "median \(p(0.5)) p95 \(p(0.95)) max \(p(1))\n"
            try? line.write(toFile: ProcessInfo.processInfo.environment["GMUX_OUT"] ?? "/dev/stdout", atomically: false, encoding: .utf8)
            exit(0)
        }
    }

    /// For tests/app.sh: real key events through the whole path, without
    /// taking the keyboard from whoever is using the Mac.
    func typeKeys() {
        func press(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = [], bare: String? = nil) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: chars, charactersIgnoringModifiers: bare ?? chars, isARepeat: false, keyCode: code)!
                if type == .keyDown, mods.contains(.command) { _ = stage.current?.term.performKeyEquivalent(with: e) } else if type == .keyDown { stage.current?.term.keyDown(with: e) } else { stage.current?.term.keyUp(with: e) }
            }
        }
        press("h", 4); press("i", 34); press(" ", 49); press("A", 0, .shift, bare: "A"); press("ř", 23); press("x", 7)
        press("\u{7f}", 51)
        stage.current?.term.insertText("🎉 diktát", replacementRange: NSRange(location: NSNotFound, length: 0))
        press("\r", 36)
        // Apart, as control-C throws away what was not read yet.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            press("\u{F702}", 123, [.function, .numericPad])
            press("\u{3}", 8, .control, bare: "c")
            press("1", 18, .command)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { press("z", 6); press("\r", 36) }
    }

    /// The panel's window number for a screenshot, and what searches find.
    func tryPicker() {
        let t = CACurrentMediaTime()
        palette.open(newPage(), over: window)
        print(String(format: "panel opens in %.1f ms", (CACurrentMediaTime() - t) * 1000))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            func look(_ q: String) {
                let t = CACurrentMediaTime()
                palette.type(q)
                print(String(format: "%-12@ %.1f ms  ", q as NSString, (CACurrentMediaTime() - t) * 1000) + palette.shown.prefix(4).map(\.title).joined(separator: "  |  "))
            }
            for q in ["gmux", "gmx", "~/work/be", "zzzqqq"] { look(q) }
            palette.open(commandPage(), over: window)
            for q in ["", "color", "quit", "split", "send", "icon", "web"] { look(q) }
            let m = NSMenu()
            bar.fill(m)
            print(m.items.map { "   | " + ($0.isSeparatorItem ? "---" : $0.title) }.joined(separator: "\n"))
            palette.type("")
            print("window", palette.window.windowNumber, window.windowNumber)
            fflush(stdout)
        }
    }

    /// Spaces, splits, groups and ending, through the functions the menus call.
    func tryWalk() {
        var steps: [(what: String, act: () -> Void, see: () -> (String, Bool), want: String)] = [], bad = 0, mark = 0.0
        func now() -> String {
            let v = stage.visible.map { "\($0.session)" + ($0.isHidden || $0.alphaValue < 1 ? "?" : "") }.sorted().joined(separator: ",")
            return "\(current?.name ?? "-") [\(v)] focus \(focused ?? 0)" + (stage.current?.term === window.firstResponder ? "" : " KEYBOARD ELSEWHERE")
        }
        func step(_ what: String, _ want: String, _ f: @escaping () -> Void) {
            steps.append((what, f, { let n = now(); return (n, n.hasPrefix(want) && !n.contains("ELSEWHERE")) }, want))
        }
        let names = Dictionary(world.sessions.map { ($0.name, $0.id) }) { a, _ in a }
        func n(_ s: String) -> Int { names[s] ?? 0 }
        func tab(_ s: String) -> Int { world.layout.tab(with: n(s))?.id ?? 0 }
        func have() -> Int { world.layout.tab(with: n("shop"))?.sessions.count ?? 0 }
        // Dragging, shortcuts and calling for attention.
        func order() -> String {
            func name(_ t: Item) -> String { t.sessions.map { session($0)?.name ?? "?" }.joined(separator: "|") }
            return current!.items.map { $0.group ? "{" + $0.tabs.map(name).joined(separator: " ") + "}" : name($0) }.joined(separator: " ")
        }
        func check(_ what: String, _ want: String, _ f: @escaping () -> Void, _ see: @escaping () -> String = order) {
            steps.append((what, f, { let n = see(); return (n, n == want) }, want))
        }
        check("branch and changes", "true", {}, { [self] in String((session(n("logs"))?.git ?? "").hasPrefix("main")) })
        step("choose gmux", "Home [\(n("gmux"))] focus \(n("gmux"))") { self.select(session: n("gmux")) }
        step("choose a split's part", "Home [\([n("shop"), n("logs"), n("review")].map(String.init).sorted().joined(separator: ","))] focus \(n("logs"))") { self.select(session: n("logs")) }
        step("part to the left", "Home [\([n("shop"), n("logs"), n("review")].map(String.init).sorted().joined(separator: ","))] focus \(n("shop"))") { self.paneLeft() }
        step("next space", "Client Work [\(n("invoices"))]") { self.nextSpace() }
        step("third space", "Lab [\(n("shader"))]") { self.go(self.world.layout.spaces[2].id) }
        step("back home, same part", "Home [\([n("shop"), n("logs"), n("review")].map(String.init).sorted().joined(separator: ","))] focus \(n("shop"))") { self.go(self.world.layout.spaces[0].id) }
        step("take review out", "Home [\([n("shop"), n("logs")].map(String.init).sorted().joined(separator: ","))]") { self.takeOut(n("review")) { _ in } }
        step("send the split to Lab", "Home [\(n("review"))]") { self.send(tab("shop"), to: self.world.layout.spaces[2].id) }
        step("follow it", "Lab [\([n("shop"), n("logs")].map(String.init).sorted().joined(separator: ","))] focus \(n("logs"))") { self.select(session: n("logs")) }
        step("end a shell in it", "Lab [\(n("shop"))] focus \(n("shop"))") { self.end([n("logs")]) }
        step("group into a split", "Home [\([n("api"), n("web")].map(String.init).sorted().joined(separator: ","))]") {
            Service.edit("group_to_split", ["id": self.world.layout.group(of: tab("api"))!.id]) { _ in self.select(session: n("web")) }
        }
        step("split with a new shell", "Home [") { self.split(n("web"), down: true) }

        func key(_ s: String, _ m: NSEvent.ModifierFlags) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0)!
            if !NSApp.mainMenu!.performKeyEquivalent(with: e) { print("    no menu item for", s) }
        }
        let line = { [self] in sidebar.line(tab($0)) }
        check("three parts", "3", {}, { [self] in String(stage.visible.count) })
        check("drag notes to the top", "notes gmux api|web|tmp orbit review", { self.sidebar.drop(.item(tab("notes")), 0, false) })
        check("drag notes down", "gmux api|web|tmp notes orbit review", { self.sidebar.drop(.item(tab("notes")), line("orbit"), false) })
        check("drag to the very end", "gmux api|web|tmp orbit review notes", { self.sidebar.drop(.item(tab("notes")), 999, false) })
        check("drag review onto orbit", "gmux api|web|tmp orbit|review notes", { self.sidebar.drop(.item(tab("review")), line("orbit"), true) })
        check("drag web out of a split", "gmux api|tmp orbit|review web notes", { self.sidebar.drop(.session(n("web")), line("notes"), false) })
        check("group gmux", "{gmux} api|tmp orbit|review web notes", { Service.edit("group", ["tabs": [tab("gmux")], "name": "G"]) })
        check("drag web into the group", "{gmux web} api|tmp orbit|review notes", { self.sidebar.drop(.item(tab("web")), 0, true) })
        check("reorder in the group", "{web gmux} api|tmp orbit|review notes", { self.sidebar.drop(.item(tab("web")), line("gmux"), false) })
        check("ctrl 2", "Client Work", { key("2", .control) }, { self.current!.name })
        check("cmd ctrl alt left", "Home", { key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option, .control]) }, { self.current!.name })
        check("cmd 1", "web", { key("1", .command) }, { self.focused.flatMap { self.session($0)?.name } ?? "-" })
        check("cmd K", "true", { key("k", .command) }, { String(self.palette.window.isVisible) })
        // States, and going to whoever waits.
        func tell(_ who: String, _ code: String) { Service.run(["send", String(n(who)), "--force", "\\033]7501;state=\(code)\\007"]) }
        func is_(_ who: String) -> String { session(n(who)).map { "\($0.doing) \($0.message ?? "") \($0.attention)" } ?? "-" }
        let at = { [self] in (current?.name ?? "-") + " " + (focused.flatMap { session($0)?.name } ?? "-") }
        check("orbit asks", "approval Apply? true", { self.palette.close(); tell("orbit", "blocked:kind=permission:msg=QXBwbHk/") }, { is_("orbit") })
        check("web finishes unseen", "done  true", { self.select(session: n("gmux")); tell("web", "done") }, { is_("web") })
        check("invoices fails", "error  true", { tell("invoices", "error") }, { is_("invoices") })
        check("shader asks", "question  true", { tell("shader", "blocked:kind=question") }, { is_("shader") })
        check("next here: the blocked", "Home orbit", { key("u", [.command, .shift]) }, at)
        check("next here: the finished", "Home web", { key("u", [.command, .shift]) }, at)
        check("looking settles it", "idle  false", {}, { is_("web") })
        check("next elsewhere: blocked", "Lab shader", { key("u", [.command, .option]) }, at)
        check("next elsewhere again", "Home orbit", { key("u", [.command, .option]) }, at)
        check("mute orbit's tab", "approval Apply? false", { Service.edit("set", ["id": tab("orbit"), "mute": "all"]) }, { is_("orbit") })
        check("and the sound of all", "error  false", { Service.edit("set", ["id": self.world.layout.spaces[1].id, "mute": "all"]) }, { is_("invoices") })
        check("unmute", "approval Apply? true", { Service.edit("set", ["id": tab("orbit"), "mute": ""]) }, { is_("orbit") })
        // Written commands.
        let first = { [self] (q: String) in typed(q).first.map { $0.title } ?? "-" }
        check("write: claude /tmp", "Claude in tmp", {}, { first("claude /private/tmp") })
        check("write: split codex", "Codex in tmp to the right", {}, { first("split codex /private/tmp") })
        check("write: @space", "Codex in tmp @ Lab", {}, { first("codex /private/tmp @lab") })
        check("write: send", "Send “orbit + review” to Lab", {}, { first("send lab") })
        check("write: a path", "tmp", {}, { first("/private/tmp").components(separatedBy: " ").last! })
        check("write: only a search", "-", {}, { first("review the") })
        check("run: space lab", "Lab", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("space lab"); self.palette.press() }, { self.current!.name })
        check("run: go web", "Home web", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("go web"); self.palette.press() }, at)
        check("run: down sh /tmp", "2 tmp", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("down sh /private/tmp"); self.palette.press() }, { "\(self.stage.visible.count) " + (self.focused.flatMap { self.session($0)?.name } ?? "-") })
        check("run: size 30", "30", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("size 30"); self.palette.press() }, {
            let r = self.tab!.root!; return String(Int(((r.parts[1].sessions.contains(self.focused!) ? 1 - r.ratio : r.ratio) * 100).rounded()))
        })
        // Parts by keyboard and by dropping, with the mouse where it would be.
        func arrow(_ k: Int, _ m: NSEvent.ModifierFlags) { key(String(UnicodeScalar(k)!), m) }
        let parts = { [self] in stage.visible.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map { session($0.session)?.name ?? "?" }.joined(separator: " ") }
        check("swap upwards", "tmp web", { self.select(session: n("web")); if self.stage.neighbour(0, 1) != nil { arrow(NSDownArrowFunctionKey, [.command, .option, .shift]) } }, parts)
        check("divider by keyboard", "true", { mark = self.tab!.root!.ratio; arrow(NSUpArrowFunctionKey, [.command, .control]) }, { String(abs(abs(self.tab!.root!.ratio - mark) - 0.05) < 0.001) })
        check("zoom", "1", { key("\r", [.command, .shift]) }, { String(self.stage.visible.filter { !$0.isHidden }.count) })
        check("zoom back", "2", { key("\r", [.command, .shift]) }, { String(self.stage.visible.filter { !$0.isHidden }.count) })
        func drop(_ c: Cargo, _ who: String, _ x: CGFloat, _ y: CGFloat) {
            let f = stage.pane(n(who))!.frame, d = Drop(c, stage.convert(NSPoint(x: f.minX + f.width * x, y: f.minY + f.height * y), to: nil))
            if stage.draggingEntered(d) == .move { _ = stage.performDragOperation(d) } else { print("    refused") }
        }
        check("drop notes on the left", "tmp notes web", { drop(.item(tab("notes")), "web", 0.05, 0.5) }, parts)
        check("drop in the middle swaps", "tmp web notes", { drop(.session(n("notes")), "web", 0.5, 0.5) }, parts)
        check("drop a part on top", "tmp notes web", { drop(.session(n("notes")), "web", 0.5, 0.05) }, parts)
        check("a part on itself", "tmp notes web", { drop(.session(n("web")), "web", 0.05, 0.5) }, parts)
        // Mouse events for whatever lies under the pointer.
        var under: NSView?
        func mouse(_ t: NSEvent.EventType, _ p: NSPoint) {
            let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch t {
            case .leftMouseDown:
                under = window.contentView!.superview!.hitTest(p)
                under?.mouseDown(with: e)
            case .leftMouseDragged: under?.mouseDragged(with: e)
            default: under?.mouseUp(with: e)
            }
        }
        func frames() -> [NSRect] { stage.visible.map(\.frame) }
        var shape: [NSRect] = []
        check("divider by mouse", "true", {
            let l = self.stage.subviews.compactMap { $0 as? Line }.first { !$0.isHidden }!, p = l.superview!.convert(NSPoint(x: l.frame.midX, y: l.frame.midY), to: nil)
            shape = frames()
            mouse(.leftMouseDown, p); mouse(.leftMouseDragged, NSPoint(x: p.x + 70, y: p.y + 70)); mouse(.leftMouseUp, NSPoint(x: p.x + 70, y: p.y + 70))
        }, { String(frames() != shape) })
        // Answering in the small window.
        check("small window", "orbit", { self.select(session: n("web")); tell("orbit", "blocked:kind=permission:msg=QXBwbHk/"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { key("\r", [.command, .option]) } }, { self.peek.isVisible ? self.peek.session.flatMap { self.session($0)?.name } ?? "-" : "-" })
        check("shows its terminal", "true", {}, { [self] in String(session(n("orbit"))?.attached ?? false) })
        check("command W there", "2 false", { _ = self.peek.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!) }, { [self] in "\(["orbit", "web"].filter { session(n($0)) != nil }.count) \(peek.isVisible)" })
        check("goes once answered", "true false", { self.look(into: n("orbit")); let was = self.peek.isVisible; mark = was ? 1 : 0; tell("orbit", "working") }, { [self] in "\(mark == 1) \(peek.isVisible)" })
        // The same for the session that is in the tab here.
        check("small window, same tab", "true orbit", { self.select(session: n("orbit")); tell("orbit", "blocked:kind=permission:msg=QXBwbHk/"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.hidden = true; self.look(into: n("orbit")); self.hidden = false } }, { [self] in "\(stage.pane(n("orbit")) == nil && session(n("orbit"))?.attached == true) \(peek.session.flatMap { session($0)?.name } ?? "-")" })
        check("stays there", "true orbit", { Service.change(["rename", String(n("notes")), "notes"]); Service.edit("set", ["id": self.tab!.id, "name": "x"]); Service.edit("set", ["id": self.tab!.id, "name": ""]) }, { [self] in "\(stage.pane(n("orbit")) == nil && session(n("orbit"))?.attached == true) \(peek.session.flatMap { session($0)?.name } ?? "-")" })
        check("and comes back", "true", { self.peek.close() }, { [self] in String(stage.pane(n("orbit")) != nil && session(n("orbit"))?.attached == true) })
        check("chosen here closes it", "true false", { self.hidden = true; self.look(into: n("orbit")); self.hidden = false; self.select(session: n("orbit")) }, { [self] in "\(stage.pane(n("orbit")) != nil) \(peek.isVisible)" })
        // A list that arrives late does not move what was chosen.
        check("choice stays", "true", { self.palette.open(self.commandPage(), over: self.window); self.palette.down(3); mark = Double(self.palette.chosen); self.palette.reload(keep: true) }, { [self] in String(palette.chosen == Int(mark) && mark == 3) })
        check("files as paths", "/tmp/a\\ b\\'c /tmp/d", { self.palette.close() }, {
            let p = NSPasteboard(name: .init("gmux-test"))
            p.clearContents()
            p.writeObjects([NSURL(fileURLWithPath: "/tmp/a b'c"), NSURL(fileURLWithPath: "/tmp/d")])
            return Ghostty.paths(p) ?? "-"
        })
        check("read aloud", "true", { self.select(session: n("notes")) }, { [self] in String((stage.current?.term.accessibilityValue() as? String ?? "").count > 1) })
        check("out of sight and back", "true", { self.window.orderOut(nil); self.stage.clear(); self.window.orderBack(nil); self.windowDidDeminiaturize(Notification(name: .init("x"))) }, { [self] in String(!stage.visible.isEmpty) })
        // The header tells of the tab.
        check("header: approval", "orbit Needs approval", { self.select(session: n("orbit")); tell("orbit", "blocked:kind=permission:msg=QXBwbHk/") }, { [self] in header.model.parts.count > 1 ? (header.model.sign == "orbit needs approval" ? "orbit Needs approval" : header.model.sign) : header.model.name + " " + header.model.sign })
        check("header: working", "false", { tell("orbit", "working") }, { [self] in String(header.model.look.doing.blocked) })
        check("password noticed", "Password", { self.select(session: n("notes")); Service.run(["send", String(n("notes")), "stty -echo; read x; stty echo"]) }, { [self] in header.model.lock.isEmpty ? "-" : header.model.lock })
        check("and over", "-", { Service.run(["send", String(n("notes")), "--force", "x"]) }, { [self] in header.model.lock.isEmpty ? "-" : header.model.lock })
        check("no login line", "false", {}, { [self] in String(stage.panes.contains { ($0.term.accessibilityValue() as? String ?? "").contains("Last login") }) })
        // Its connection to the service lost, as after a long hang.
        check("terminal comes back", "true", {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            p.arguments = ["-P", String(getpid())]
            try? p.run()
            p.waitUntilExit()
        }, { [self] in String(stage.current != nil && session(n("notes"))?.attached == true) })
        // Naming and colouring in one small panel.
        check("name and colour", "Session", { self.select(session: n("notes")); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { key("r", .command) } }, { [self] in style.isVisible ? style.kind?.rawValue ?? "-" : "-" })
        var before = ""
        func hue() -> String { world.layout.tab(with: n("notes"))?.color ?? "-" }
        check("colour at once", "true", { before = hue(); if self.tab?.isSplit == true { self.style.press(#selector(NSResponder.insertTab(_:))) }; self.style.press(#selector(NSResponder.moveDown(_:))) }, { String(hue() != before) })
        check("escape undoes it", "true false", { self.style.press(#selector(NSResponder.cancelOperation(_:))) }, { [self] in "\(hue() == before) \(style.isVisible)" })
        check("space by name", "Den blue", { self.style.open(.space); self.style.write("Den"); self.style.press(#selector(NSResponder.insertNewline(_:))) }, { [self] in "\(current?.name ?? "") \(current?.color ?? "")" })
        check("written", "Home", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("rename space Home"); self.palette.press() }, { [self] in current?.name ?? "" })
        // Notifications: only what is new, and only while away.
        var gone = true
        func news() -> [Int] { notifier.update(wanting(world.sessions).filter { !isSeen($0.id) }, on: world.layout.on("notify"), away: { gone }, still: { _ in nil }) }
        var heard: [Int] = []
        check("no old news", "[]", {}, { "\(news())" })
        check("news", "[\(n("orbit"))]", { heard = []; self.service.onWorld = { [self] in let was = wanting(world.sessions).map(\.id); update($0); heard += wanting(world.sessions).map(\.id).filter { !was.contains($0) } }; tell("orbit", "blocked:kind=question") }, { "\(heard)" })
        // Looking for text.
        check("find here", "1 of 1", { self.select(session: n("notes")); Service.run(["send", String(n("notes")), "echo need''le"]); DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.stage.find("needle"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.stage.search.step(false) } } }, { self.stage.search.shown })
        check("and done", "true", { self.stage.search.close() }, { [self] in String(stage.search.isHidden && window.firstResponder === stage.current?.term) })
        check("find everywhere", "needle notes", {}, { [self] in typed("find needle").first.map { "\($0.title) \($0.detail)" } ?? "-" })
        check("find nothing", "“zzqq” is in no session", {}, { [self] in typed("find zzqq").first?.title ?? "-" })
        // Its folder deleted under a running service.
        check("folder deleted", "true", { try? FileManager.default.removeItem(atPath: (Service.socketPath as NSString).deletingLastPathComponent) }, { [self] in String((world.problems ?? []).contains { $0.contains("deleted or moved") } && world.sessions.count > 5) })
        check("and it still works", "Again", { Service.change(["rename", String(n("notes")), "Again"]) }, { [self] in session(n("notes"))?.name ?? "-" })
        check("dismissed", "0", { self.shotNotice(); Service.change(["dismiss"]) }, { [self] in String(world.problems?.count ?? 0) })
        check("about, looking for updates", "Looking for a newer gmux…", { self.about(); self.updater.phase = .checking }, { self.info.words })
        check("up to date", "gmux is up to date", { self.updater.phase = .current }, { self.info.words })
        check("about closed", "false", { self.info.close() }, { String(self.info.isVisible) })
        check("help", "welcome", { self.openHelp() }, { self.manual.words })
        check("shortcuts as a keyboard", "keys keyboard", { self.manual.open("keys", .keyboard) }, { self.manual.words })
        func press(_ code: UInt16, _ c: String, _ m: NSEvent.ModifierFlags) { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: 0, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code) { _ = self.manual.key(e) } }
        check("a key says what it does", "⌘ ⏎   is free", { press(36, "\r", .command) }, { self.manual.said })
        check("and with others", "⌥ ⌘ ⏎   Answer the Next One Here", { press(36, "\r", [.command, .option]) }, { self.manual.said })
        check("no two shortcuts are the same", "", {}, { let a = Shortcut.all().map { $0.caps.joined() }; return Set(a.filter { k in a.filter { $0 == k }.count > 1 }).sorted().joined(separator: " ") })
        check("shortcuts in \u{2318}K are those of the menus", "", {}, { [self] in
            func flat(_ s: String) -> String { String(s.sorted()) }
            let all = Set(Shortcut.all().map { flat($0.caps.joined()) })
            return commandPage().entries("").filter { !$0.keys.isEmpty && !all.contains(flat($0.keys)) }.map(\.title).joined(separator: ", ")
        })
        check("help closed", "false", { self.manual.close() }, { String(self.manual.isVisible) })
        check("feature off", "false", { Service.edit("option", ["key": "context", "on": false]) }, { String(self.world.layout.on("context")) })
        check("and on", "true", { Service.edit("option", ["key": "context", "on": true]) }, { String(self.world.layout.on("context")) })
check("scrollback", "10000", { self.palette.open(self.settingsPage(), over: self.window); self.palette.type("scrollback"); self.palette.press(); self.palette.type("10 000"); self.palette.press() }, { String(self.world.layout.lines) })
        // Another service under the terminals: they stay, and so does what runs in them.
        var pid: Int32 = 0, kept: [ObjectIdentifier] = [], ran: [Int32] = []
        func swap(_ f: @escaping () -> Void) {
            pid = Service.status()?.pid ?? 0
            (kept, ran) = (stage.panes.map(ObjectIdentifier.init), world.sessions.map(\.pid))
            f()
        }
        func swapped() -> String {
            guard let now = Service.status()?.pid, now != pid else { return "same service" }
            guard world.sessions.map(\.pid) == ran, stage.panes.map(ObjectIdentifier.init) == kept else { return "changed" }
            return stage.panes.allSatisfy { session($0.session)?.attached ?? false } ? "all there" : "not attached"
        }
        check("another service", "all there", { swap { Service.restart(gentle: true) { if let e = $0 { print("   ", e) } } } }, swapped)
        check("still typed into", "true", { Service.run(["send", String(self.stage.current!.session), "echo af''ter"]) }, { [self] in String((stage.current?.term.accessibilityValue() as? String)?.contains("after") ?? false) })
        check("service crashed", "all there", { swap { kill(pid, SIGKILL) } }, swapped)
        check("said so", "true", {}, { [self] in String((world.problems ?? []).contains { $0.contains("stopped unexpectedly") }) })
        check("dismissed too", "0", { Service.change(["dismiss"]) }, { [self] in String(world.problems?.count ?? 0) })
        // What Claude asks, on a card.
        let asks = { (k: String) in Service.run(["send", String(n("gmux")), "--force", Controller.prompt(k)]) }
        let shown = { [self] in card.isVisible ? "\(card.ask?.kind ?? "-") \(card.ask?.choices.count ?? 0)" : "none" }
        check("a card", "command 3", { self.select(session: n("notes")); asks("command"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if let s = self.session(n("gmux")) { self.card.offer(s) { print("    no card") } } } }, shown)
        check("not by a stray click", "npm publish --access public", { self.card.tooEarly(1) }, { [self] in card.isVisible && !card.answered ? card.ask?.what ?? "-" : "sent" })
        check("something else is asked", "question 4", { asks("question") }, shown)
        check("wants words", "true", { self.card.press(4) }, { [self] in String(card.writing) })
        check("its next question", "command 3", { asks("command") }, shown)
        check("an answer goes out", "true", { self.card.press(1) }, { [self] in String(card.answered) })
        check("and goes to the agent", "none", { tell("gmux", "working") }, shown)
        check("asked once more", "command 3", { asks("command"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.card.open(n("gmux")) } }, shown)
        check("answered in its terminal", "none", { tell("gmux", "idle") }, shown)
        check("put away stays away", "none", { asks("command"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.card.open(n("gmux")); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.card.putAway(); if let s = self.session(n("gmux")) { self.card.offer(s) { print("    told") } } } } }, shown)
        check("the same later is news", "command 3", { tell("gmux", "idle"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { asks("command"); DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if let s = self.session(n("gmux")) { self.card.offer(s) {} } } } }, shown)
        check("over", "none", { tell("gmux", "idle") }, shown)
        func soon(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        check("shortcut, nobody waits", "Nobody needs an answer", { for s in self.world.sessions where s.doing.blocked { tell(s.name, "idle") }; soon(0.8) { self.keys.pretend(.card) } }, { [self] in card.note.words })
        check("shortcut brings the card", "command 3", { asks("command"); soon(0.5) { self.keys.pretend(.card) } }, shown)
        check("a number at once, after a click", "true", { soon(0.8) { self.card.type("1", 18, [.control, .option]) } }, { [self] in String(card.answered) })
        check("and over", "none", { tell("gmux", "idle") }, shown)
        // Private tabs.
        let hides = { [self] in "\(stage.locked) \(!stage.veil.isHidden) \(window.firstResponder === stage.veil) \(session(n("gmux"))?.detail ?? "-")" }
        check("made private", "true true true Private", { self.select(session: n("gmux")); soon(0.3) { self.lockTab() } }, hides)
        check("no key gets through", "false false", { self.stage.focus(n("gmux")); self.window.makeFirstResponder(self.stage.current?.term) }, { [self] in "\(window.firstResponder is TerminalView) \(stage.current?.term.accessibilityValue() != nil)" })
        check("opened", "false false true", { self.unlocked(self.tab!.id) }, { [self] in "\(stage.locked) \(!stage.veil.isHidden) \(window.firstResponder is TerminalView && !(session(n("gmux"))?.hidden ?? false))" })
        check("locks when left", "false false Private", { self.select(session: n("notes")) }, { [self] in "\(stage.locked) \(!stage.veil.isHidden) \(session(n("gmux"))?.detail ?? "-")" })
        check("and is when back", "true true true Private", { self.select(session: n("gmux")) }, hides)
        check("a finger for another tab", "true", { self.unlocked(tab("notes")) }, { [self] in String(stage.locked) })
        check("no card and no small window", "none false gmux", { self.select(session: n("notes")); asks("command"); soon(0.5) { self.card.open(n("gmux")) } }, { [self] in "\(shown()) \(peek.isVisible) \(focused.flatMap { session($0)?.name } ?? "-")" })
        check("its words stay out of the lists", "", { tell("gmux", "blocked:kind=permission:msg=QXBwbHk/") }, { [self] in (commandPage().entries("").map(\.detail) + [window.subtitle, headline().sub, headline().folder]).filter { $0.contains("Apply") || $0.contains("npm") }.joined() })
        check("not found by its text", "“npm publish” is in no session", {}, { [self] in typed("find npm publish").first?.title ?? "-" })
        check("locks at once", "true", { self.unlocked(self.tab!.id); soon(0.2) { self.lock() } }, { [self] in String(stage.locked && opened == nil) })
        check("still private in a split", "true true", { Service.edit("join", ["session": n("gmux"), "with": n("notes"), "down": false]); soon(0.5) { self.select(session: n("notes")) } }, { [self] in "\(stage.locked) \(self.tab?.isSplit ?? false)" })
        check("and out of it", "true true", { Service.edit("break", ["session": n("gmux")]) }, { [self] in "\(isPrivate(n("gmux"))) \(isPrivate(n("notes")))" })
        check("no longer", "false false false", { for w in ["gmux", "notes"] { Service.edit("set", ["id": tab(w), "private": false]) }; tell("gmux", "idle") }, { [self] in "\(isPrivate(n("gmux"))) \(isPrivate(n("notes"))) \(stage.locked)" })
        check("quick terminal", "true Quick", { self.keys.pretend(.quick) }, { [self] in "\(quick.isVisible) \(world.layout.space(of: world.layout.tab(with: quick.session)?.id)?.name ?? "-")" })
        check("not among the spaces", "", {}, { [self] in (world.layout.shown.map(\.name) + others().map(\.title)).filter { $0.contains("Quick") && $0.contains("pace") || $0 == "Quick" }.joined() })
        check("chosen in a list it opens there", "true false", { let q = self.quick.session ?? 0; self.quick.toggle(); soon(0.3) { self.select(session: q) } }, { [self] in "\(self.quick.isVisible) \(self.tab?.sessions.contains(self.quick.session ?? 0) ?? false)" })
        var fast = 0
        check("a private one", "false true", { fast = self.quick.session ?? 0; self.quick.toggle(); Service.edit("set", ["id": self.world.layout.tab(with: fast)!.id, "private": true]) }, { [self] in "\(quick.isVisible) \(isPrivate(fast))" })
        check("comes behind its lock", "false true true", { self.select(session: fast) }, { [self] in "\(quick.isVisible) \(stage.locked) \(focused == fast)" })
        check("open for all again", "false", { Service.edit("set", ["id": self.world.layout.tab(with: fast)!.id, "private": false]) }, { [self] in String(isPrivate(fast)) })
        check("and back again, the only one", "true true 1", { self.select(session: n("notes")); self.quick.toggle() }, { [self] in "\(quick.isVisible) \(quick.session == fast) \(world.layout.spaces.last?.sessions.count ?? 0)" })
        check("put away, and it goes on", "false true", { fast = self.quick.session ?? 0; self.quick.toggle() }, { [self] in "\(quick.isVisible) \(session(fast) != nil)" })
        check("the same again", "true", { self.quick.toggle() }, { [self] in String(quick.session == fast) })
        check("kept as a tab", "Home false", { self.go(self.world.layout.spaces[0].id); self.quick.keep() }, { [self] in "\(world.layout.space(of: world.layout.tab(with: fast)?.id)?.name ?? "-") \(quick.isVisible)" })
        check("and its space is gone", "false", {}, { [self] in String(world.layout.spaces.contains(where: \.isQuick)) })
        check("ended, it leaves nothing", "false false", { self.quick.toggle(); soon(1) { if let q = self.quick.session { Service.run(["kill", String(q)]) } } }, { [self] in "\(quick.isVisible) \(world.layout.spaces.contains(where: \.isQuick))" })
        check("fold a group", "-1", { Service.edit("set", ["id": self.world.layout.group(of: tab("gmux"))!.id, "collapsed": true]) }, { String(self.sidebar.line(tab("gmux"))) })
        func tap(_ code: UInt16) { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { _ = menus.key(e) } }
        check("closed, but the tab in view shows", "true true", { self.select(tab: tab("gmux")) }, { [self] in "\(sidebar.line(tab("gmux")) >= 0) \(world.layout.group(of: tab("gmux"))?.collapsed ?? false)" })
        check("gone when another one is", "-1", { self.select(tab: tab("orbit")) }, { String(self.sidebar.line(tab("gmux"))) })
        check("right click", "true true", { self.sidebar.poke(tab("orbit")) }, { [self] in "\(menus.titles.count > 5) \(menus.titles.last?.hasPrefix("End ") ?? false)" })
        check("menu by keyboard", "true", { tap(125) }, { [self] in String(menus.current != "" && menus.current == menus.titles.first) })
        check("what ends is last", "true", { tap(126) }, { [self] in String(menus.current != "" && menus.current == menus.titles.last) })
        check("a command from the menu", "true 0", { for _ in self.menus.titles where self.menus.current != "Make Tab Private" { tap(125) }; tap(36) }, { [self] in "\(world.layout.item(tab("orbit"))?.private ?? false) \(menus.titles.count)" })
        var shorts = -1, named = ""
        func menuW() -> Bool { NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13).map(menus.key) ?? false }
        var held = false
        check("of the tab in front, with shortcuts", "true", { self.sidebar.poke(tab("orbit")) }, { [self] in String(menus.shortcuts > 0) })
        check("of another, no shortcut ends the wrong one", "0 true 0 true", { self.sidebar.poke(self.current!.tabs.first { $0.id != self.tab?.id && self.sidebar.line($0.id) >= 0 }?.id ?? 0); named = self.menus.titles.last ?? ""; shorts = self.menus.shortcuts; held = menuW() }, { [self] in "\(shorts) \(held) \(menus.titles.count) \(named.hasPrefix("End "))" })
        check("esc closes the menu", "0", { self.sidebar.poke(tab("orbit")); tap(53) }, { String(self.menus.titles.count) })
        var i = 0
        func go() {
            guard i < steps.count else {
                print("window 0", window.windowNumber)
                print(bad == 0 ? "walk: all \(i) good" : "walk: \(bad) of \(i) BAD")
                return void(fflush(stdout))
            }
            let s = steps[i], t = CACurrentMediaTime(), already = s.see().1
            i += 1
            s.act()
            // As soon as it is right; if it was before, it has to stay so for a while.
            func look() {
                let (got, good) = s.see(), took = CACurrentMediaTime() - t
                if good ? already && took < 0.5 : took < 2 { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: look) }
                if !good { bad += 1 }
                print(good ? "ok " : "BAD", s.what.padding(toLength: 26, withPad: " ", startingAt: 0), got, good ? "" : "  wanted " + s.want)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: go)
            }
            look()
        }
        go()
    }

    private func shotNotice() {
        guard let v = window.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "gmux-notice.png"))
    }

    private func void(_: Int32) {}

    /// Cards that come by themselves, for tests/cards.py: everything goes through
    /// the list of the service, as with a person in front of it.
    func tryCards() {
        let home = ProcessInfo.processInfo.environment["GMUX_HOME"]!
        var steps: [(String, String, Double, () -> Void, () -> String)] = [], bad = 0
        func check(_ what: String, _ want: String, stay: Double = 0, _ f: @escaping () -> Void, _ see: @escaping () -> String) { steps.append((what, want, stay, f, see)) }
        func n(_ s: String) -> Int { world.sessions.first { $0.name == s }?.id ?? 0 }
        func id(_ s: String) -> String { "0a1b2c3d-0000-4000-8000-00000000000" + String(["one", "two", "three", "far"].firstIndex(of: s)! + 1) }
        func put(_ f: String, _ t: String) { try? t.write(toFile: home + "/" + f, atomically: true, encoding: .utf8) }
        func says(_ s: String, _ t: String) { put("more." + id(s), t); Service.run(["send", String(n(s)), "--force", "--no-enter", "x"]) }
        func blocks(_ s: String, _ k: String) { put("block." + id(s), Controller.prompt(k)); Service.run(["send", String(n(s)), "--force", "--no-enter", "x"]) }
        func log(_ s: String) -> String { ((try? String(contentsOfFile: home + "/log." + id(s), encoding: .utf8)) ?? "").replacingOccurrences(of: "x", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func soon(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        let card = { [self] in self.card.isVisible ? "\(self.card.session.flatMap { session($0)?.name } ?? "-") \(self.card.ask?.kind ?? "-")" : "none" }
        func reset() { self.card.putAway(); for s in world.sessions where s.attention { Service.run(["seen", String(s.id)]) } }

        check("nothing at first", "none", { self.posed = true; self.select(session: n("notes")) }, card)
        check("in front, one asks", "one asks", { says("one", "All of it is ready now. Shall I push it?") }, card)
        check("inside gmux, not in the middle", "true", {}, { [self] in String(window.frame.maxX - self.card.place.maxX < 40 && window.frame.maxY - self.card.place.maxY < 120) })
        check("no small window", "false", {}, { [self] in String(peek.isVisible) })
        check("half an answer stays", "one asks not yet", stay: 2.5, { self.card.write("not yet", send: false); blocks("two", "command"); says("three", "Two ways are open here. Which one do you want?") }, { [self] in "\(card()) \(self.card.written)" })
        check("also when it goes on by itself", "one asks half", stay: 2.5, { self.card.putAway(); reset(); says("one", "The first part is done now. Shall I go on?"); func when(_ k: Int) { if self.card.isVisible { self.card.write("half", send: false); says("one", "Never mind that, it is solved. Is that fine?") } else if k > 0 { soon(0.2) { when(k - 1) } } }; soon(0.5) { when(15) } }, { [self] in self.card.written.isEmpty ? "one asks half" : "\(card()) \(self.card.written)" })
        check("and is not sent to the wrong question", "one asks half ", { self.card.write("half") }, { [self] in "\(card()) \(self.card.written) \(log("one"))" })
        check("written anew, half an answer again", "one asks not yet", { self.card.close(); reset(); try? FileManager.default.removeItem(atPath: home + "/log." + id("one")); says("one", "All of it is ready now. Shall I push it?"); func when(_ k: Int) { if self.card.isVisible { self.card.write("not yet", send: false); blocks("two", "command"); says("three", "Two ways are open here. Which one do you want?") } else if k > 0 { soon(0.2) { when(k - 1) } } }; soon(0.5) { when(15) } }, { [self] in "\(card()) \(self.card.written)" })
        check("its keys fit when more wait", "true true", {}, { [self] in "\(self.card.offers.contains("⌘N next|")) \(self.card.fits)" })
        check("sent, and the next one is there", "two command", { self.card.write("not yet, wait") }, card)
        check("it arrived", "not yet, wait", {}, { log("one") })
        check("then the question", "three asks", { put("more." + id("two"), "The command went through without a problem."); self.card.press(1) }, card)
        check("no yes to a choice", "0", {}, { [self] in String(self.card.rowCount) })
        check("later is later", "none", stay: 2.5, { self.card.putAway(); Service.change(["rename", String(n("notes")), "notes"]) }, card)
        check("yes with one click", "Yes, go ahead", { try? FileManager.default.removeItem(atPath: home + "/log." + id("three")); says("three", "The tests are green again. Shall I go on?"); func when(_ k: Int) { if self.card.isVisible { self.card.yes() } else if k > 0 { soon(0.2) { when(k - 1) } } }; soon(0.5) { when(15) } }, { log("three") })
        check("finished work is quiet", "none", stay: 2.5, { reset(); says("one", "Everything is written and tested by now.") }, card)
        check("but can be read", "one said", { self.answerNext() }, card)
        check("seen, and it is over", "none", { self.card.close(); reset() }, card)
        check("no card for what is in view", "none", stay: 2.5, { self.select(session: n("one")); soon(0.3) { says("one", "This one you can see yourself. Is it fine?") } }, card)
        check("nor when they are off", "none", stay: 2.5, { self.select(session: n("notes")); Service.run(["option", "replies", "off"]); soon(0.4) { says("two", "Another part is ready to go. Shall I start it?") } }, card)
        check("another space, by the banner", "far asks", { Service.run(["option", "replies", "on"]); reset(); self.card.close(); Service.run(["option", "replies", "off"]); says("far", "The export is finished over here. Shall I send it?"); soon(1.8) { self.answerElsewhere() } }, card)
        check("gone when they go there", "none", { Service.run(["option", "replies", "on"]); self.select(session: n("far")) }, card)
        check("no private one", "none", stay: 2.5, { self.select(session: n("notes")); reset(); Service.edit("set", ["id": self.world.layout.tab(with: n("two"))!.id, "private": true]); soon(0.5) { says("two", "A secret thing is ready here. Shall I tell it?") } }, card)
        // Over the quick terminal: the shortcuts are for what came last, and typing is not.
        func press(_ s: String, _ m: NSEvent.ModifierFlags = .command, again: Bool = false) -> Bool {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: m, timestamp: 0, windowNumber: self.quick.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: again, keyCode: 99) else { return false }
            if self.card.takes(e) { return true }
            if self.posedHolder === self.quick { _ = self.quick.performKeyEquivalent(with: e) }
            return false
        }
        var pressed: [Bool] = [], seenKeys = ""
        func fresh(_ s: String, _ t: String, _ then: @escaping () -> Void) { self.card.close(); reset(); says(s, t); func when(_ k: Int) { if self.card.isVisible { self.card.old(); then() } else if k > 0 { soon(0.01) { when(k - 1) } } }; soon(0.5) { when(400) } }
        check("quick terminal open", "true", { Service.edit("set", ["id": self.world.layout.tab(with: n("two"))!.id, "private": false]); self.select(session: n("notes")); self.quick.toggle() }, { [self] in String(quick.isVisible && quick.session != nil) })
        check("a card beside it, not over it", "one asks false", { self.posedHolder = self.quick; fresh("one", "This part is ready as well. Shall I push it now?") {} }, { [self] in "\(card()) \(self.card.place.intersects(quick.frame))" })
        check("it says which keys are its own", "true true", {}, { [self] in "\(self.card.offers.contains("⌘T terminal")) \(self.card.offers.contains("⌘⏎ go there"))" })
        check("typing is not for the card", "false false false", { pressed = [press("y", []), press("1", []), press("c")] }, { pressed.map(String.init).joined(separator: " ") })
        check("⌘Y is, and it is sent", "true Yes, go ahead", { try? FileManager.default.removeItem(atPath: home + "/log." + id("one")); pressed = [press("y")] }, { "\(pressed[0]) \(log("one"))" })
        check("⌘W puts the card away, held down too, and ends nothing", "true true none true", { let q = self.quick.session; fresh("one", "Another part is ready by now. Shall I push that?") { pressed = [press("w"), press("w", again: true)]; soon(1) { pressed.append(self.quick.session == q && q != nil) } } }, { pressed.count > 2 ? "\(pressed[0]) \(pressed[1]) \(card()) \(pressed[2])" : "-" })
        check("a key that was on its way goes where it was meant to", "false one asks", { self.card.close(); reset(); says("one", "One more part is ready by now. Shall I push it?"); func when(_ k: Int) { if self.card.isVisible { pressed = [press("d")] } else if k > 0 { soon(0.02) { when(k - 1) } } }; soon(0.5) { when(200) } }, { [self] in self.card.isVisible ? "\(pressed[0]) \(card())" : "-" })
        check("the keyboard goes back to where it was", "true", { self.card.pretend(from: self.quick); self.card.putAway() }, { [self] in String(given === quick) })
        check("⌥⌘⏎ does not keep it as a tab", "true", stay: 1, { _ = press("\r", [.command, .option]) }, { [self] in String(quick.isVisible && quick.session != nil) })
        check("over the main window ⌘T and ⌘D stay its own", "false false true true", { self.quick.leave(); self.posedHolder = self.window; fresh("one", "The last part is ready by now. Shall I push it?") { pressed = [press("t"), press("d"), self.card.offers.contains(" then|⌘T terminal|") && self.card.offers.hasSuffix("|⌘⏎ go there|⌘D seen|esc later") && self.card.fits, press("y")] } }, { pressed.map(String.init).joined(separator: " ") })
        check("over the main window ⌘⏎ goes there, and too early it does nothing", "true one asks true none one", {
            self.select(session: n("notes")); self.posedHolder = self.window; self.card.close(); reset(); says("one", "That was really the last part. Shall I push it?")
            func when(_ k: Int) {
                guard self.card.isVisible else { return k > 0 ? soon(0.02) { when(k - 1) } : () }
                seenKeys = "\(press("\r")) \(card())"
                self.card.old()
                seenKeys += " \(press("\r"))"
            }
            seenKeys = ""; soon(0.5) { when(200) }
        }, { [self] in "\(seenKeys) \(card()) \(focused.flatMap(session)?.name ?? "")" })
        check("full screen has nothing to see through", "false true false", stay: 1.5, {
            self.select(session: n("notes"))        // a while before it asks again: what was just read brings no card
            func clear() -> String { String(self.window.isOpaque) }
            let note = Notification(name: NSWindow.willEnterFullScreenNotification), was = clear()
            (self as NSWindowDelegate).windowWillEnterFullScreen?(note); let full = clear()
            (self as NSWindowDelegate).windowDidExitFullScreen?(note); seenKeys = "\(was) \(full) \(clear())"
        }, { seenKeys })
        check("over another app none, but they are there to be read", "false true", { self.posedHolder = self.peek; self.posedHolder = nil; fresh("one", "The very last part is ready. Shall I push it?") { pressed = [press("y"), self.card.offers.contains(" then|⌘T terminal|") && self.card.offers.hasSuffix("|⌘⏎ go there|⌘D seen|esc later") && self.card.fits] } }, { pressed.map(String.init).joined(separator: " ") })
        check("tidy", "none", { self.card.close(); reset(); for x in self.world.layout.spaces.first(where: \.isQuick)?.sessions ?? [] { Service.run(["kill", String(x)]) } }, card)
        // Marked, and it stays until they come back.
        check("marked while in view", "true", stay: 1.5, { self.select(session: n("one")); soon(0.4) { self.markSession() } }, { [self] in String(session(n("one"))?.marked ?? false) })
        check("still when elsewhere", "true true", { self.select(session: n("notes")) }, { [self] in "\(session(n("one"))?.marked ?? false) \(session(n("one"))?.attention ?? false)" })
        check("cleared when back", "false", { self.select(session: n("one")) }, { [self] in String(session(n("one"))?.marked ?? false) })
        // The same conversation twice, and one brought back.
        var count = 0, old: [Int] = []
        check("a fork beside it", "true", { count = self.tab?.sessions.count ?? 0; self.fork(n("one")) }, { [self] in String((tab?.sessions.count ?? 0) == count + 1) })
        check("reopened", "true", { old = self.world.sessions.map(\.id); let id = n("three"); Service.run(["kill", String(id)]); soon(1) { self.reopen() } }, { [self] in String(world.sessions.contains { $0.name == "three" && !old.contains($0.id) }) })
        check("begins with a task", "claude|fi the login", { self.palette.open(self.commandPage(), over: self.window); self.palette.type("claude \(home): fi the login") ; self.palette.press() }, { ((try? String(contentsOfFile: home + "/args", encoding: .utf8)) ?? "").hasSuffix("--\0fi the login\0") ? "claude|fi the login" : "-" })
        // Paths in the text.
        let top = home + "/repo"
        func link(_ t: String, _ dir: String = "/src") -> () -> Void { { Links.last = ""; Links.open(t, in: top + dir, .white) } }
        let opened = { Links.last.replacingOccurrences(of: top, with: "") }
        check("a file and its line", "text /src/a.rs:42", link("a.rs:42:7"), opened)
        check("as seen from the top", "text /src/a.rs", link("b/src/a.rs"), opened)
        check("with words behind it", "text /src/a.rs:3", link("src/a.rs(3,1) is wrong"), opened)
        check("a script is only read", "text /run.command", link("../run.command"), opened)
        check("a program is only shown", "other /Bad.app", link("file://localhost\(top)/Bad%2Eapp"), opened)
        check("a pipe holds nothing up", "other /pipe", link("/\(top)/pipe"), opened)
        check("not there", "nothing That file is not there", link("src/b.rs:1"), { [self] in opened() + " " + self.card.note.words })
        check("a real link", "https://example.com/a:1", link("https://example.com/a:1"), opened)
        // The person's Ghostty settings, and text made bigger.
        let conf = home + "/.config/ghostty/config"
        check("settings read again", "true", { try? "font-size = 17\n".write(toFile: conf, atomically: true, encoding: .utf8); self.reloadGhostty() }, { String(Ghostty.shared.value("font-size", Float(0)) == 17) })
        check("and what is wrong in them", "Something in them is wrong", { try? "font-size = 17\nno-such-thing = 1\n".write(toFile: conf, atomically: true, encoding: .utf8); self.reloadGhostty() }, { self.card.note.words })
        check("bigger", "19", { self.select(session: n("notes")); self.bigger(); self.bigger() }, { [self] in String(Int(stage.pane(n("notes"))?.term.textSize ?? 0)) })
        check("and stays so", "19", { self.select(session: n("one")); if let p = self.stage.pane(n("notes")) { self.stage.drop(p) }; self.select(session: n("notes")) }, { [self] in String(Int(stage.pane(n("notes"))?.term.textSize ?? 0)) })
        check("the note instead of a beep", "Nobody waits in another space", { reset(); soon(0.6) { self.nextElsewhere() } }, { self.card.note.words })
        check("tables", "│ part  │ now   │ login │ 80 ms a  ·  \(String(repeating: "w", count: 70)) x", {}, { Card.tables(["| part | now |", "|---|---|", "| **login** | 80 ms |", "", "| a | \(String(repeating: "w", count: 70)) |", "x"]).filter { !$0.isEmpty }.joined(separator: " ") })
        // Time in a state.
        check("how long it is so", "Asks you something · 2 h", {}, {
            let s = try? JSONDecoder().decode(Session.self, from: Data("{\"id\":1,\"name\":\"a\",\"title\":\"\",\"cwd\":\"/\",\"pid\":1,\"attached\":false,\"attention\":true,\"state\":\"done\",\"asks\":true,\"agent\":\"claude\",\"since\":\(Int(Date().timeIntervalSince1970) - 7300)}".utf8))
            return s?.detail ?? "-"
        })

        var i = 0
        let only = ProcessInfo.processInfo.environment["GMUX_ONLY"]
        func go() {
            guard i < steps.count else {
                print("cards: " + (bad == 0 ? "all \(steps.count) right" : "\(bad) wrong"))
                fflush(stdout)
                return
            }
            let (what, want, stay, act, see) = steps[i], t = CACurrentMediaTime()
            i += 1
            if let only, !what.contains(only) { return go() }
            act()
            func look() {
                let got = see(), took = CACurrentMediaTime() - t
                if stay > 0 ? took < stay : got != want && took < 5 { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: look) }
                if got != want { bad += 1 }
                print(got == want ? "ok " : "BAD", what.padding(toLength: 30, withPad: " ", startingAt: 0), got, got == want ? "" : "  wanted " + want)
                fflush(stdout)
                soon(0.05, go)
            }
            look()
        }
        go()
    }

    /// Everything at once, and who asks 1Password; see tests/overview.py.
    func tryOverview() {
        let home = ProcessInfo.processInfo.environment["GMUX_HOME"]!
        var steps: [(String, String, () -> Void, () -> String)] = [], bad = 0
        func check(_ what: String, _ want: String, _ f: @escaping () -> Void, _ see: @escaping () -> String) { steps.append((what, want, f, see)) }
        func n(_ s: String) -> Int { world.sessions.first { $0.name == s }?.id ?? 0 }
        func says(_ s: String) -> String { overview.said(n(s)) }
        func name(_ id: Int?) -> String { id.flatMap { session($0)?.name } ?? "-" }
        func key(_ c: UInt16) { if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: c) { window.sendEvent(e) } }
        func here() -> String { window.firstResponder === overview ? "overview" : window.firstResponder is TerminalView ? "terminal" : "other" }
        func shot(_ n: String, _ w: Int) { print("shot", n, w); fflush(stdout) }

        check("closed at first", "false terminal", { self.window.setContentSize(NSSize(width: 1240, height: 800)); self.select(session: n("notes")) }, { [self] in "\(overview.isOpen) \(here())" })
        check("its button opens it, and is lit", "true overview 8 true", { _ = self.sidebar.all.accessibilityPerformPress() }, { [self] in "\(overview.isOpen) \(here()) \(overview.order.count) \(sidebar.all.on)" })
        check("by what they need", "Needs you, Needs you, Finished, Waiting for a usage limit, Working, Quiet", {}, { [self] in ["ship", "deploy", "guide", "api", "busy", "notes"].map { overview.part(n($0)) }.joined(separator: ", ") })
        check("who waits for a yes is first", "deploy", {}, { [self] in name(overview.order.first) })
        check("the question, not all of it", "true", {}, { String(says("ship").contains("|Shall I push it to the main branch?|")) })
        check("the last words", "true", {}, { String(says("guide").contains("The guide is written and checked. It has nine pages")) })
        check("what is asked", "true", {}, { String(says("deploy").contains("npm publish --access public")) })
        check("until when", "true", {}, { String(says("api").contains("Usage limit until ") && says("api").contains("|Half of the rules are in place.|")) })
        check("nothing of a private one", "secret|Private||", {}, { says("secret") })
        check("how many", "true", {}, { [self] in String(overview.line.contains("2 need you  ·  1 works  ·  1 is finished  ·  1 waits for a limit  ·  3 are quiet")) })
        check("a picture", "true", { shot("overview", self.window.windowNumber); DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.posed = true } }, { [self] in String(posed == true) })
        check("nothing is seen behind it", "false false", {}, { [self] in "\(inView(n("notes"))) \(isSeen(n("notes")))" })
        check("right", "ship", { key(124) }, { [self] in name(overview.chosen) })
        check("down, and back", "api ship", { key(125) }, { [self] in let a = name(overview.chosen); if a == "api" { key(126) }; return "\(a) \(name(overview.chosen))" })
        check("no key reaches the terminal", "overview", { key(0) }, here)
        check("a menu command does nothing unseen", "8 true", { self.splitRight() }, { [self] in "\(world.sessions.count) \(overview.isOpen)" })
        check("narrow", "true 8", { self.window.setContentSize(NSSize(width: 640, height: 480)) }, { [self] in "\(overview.isOpen) \(overview.order.count)" })
        check("a picture of that", "true", { self.posed = nil; shot("narrow", self.window.windowNumber); DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.posed = true } }, { [self] in String(posed == true) })
        check("esc, and the keyboard is back", "false terminal notes false", { key(53) }, { [self] in "\(overview.isOpen) \(here()) \(name(focused)) \(sidebar.all.on)" })
        check("Return goes there", "false terminal ship", { self.window.setContentSize(NSSize(width: 1240, height: 800)); self.toggleOverview(); key(124); key(36) }, { [self] in "\(overview.isOpen) \(here()) \(name(focused))" })
        check("into another space", "Lab deploy", { self.toggleOverview(); key(36) }, { [self] in "\(current?.name ?? "-") \(name(focused))" })
        check("Space answers", "true guide true", { self.toggleOverview(); for _ in 0..<6 where name(self.overview.chosen) != "guide" { key(124) }; key(49) }, { [self] in "\(card.isVisible) \(name(card.session)) \(overview.isOpen)" })
        check("who comes back sees what was", "true", { self.card.close(); self.overview.close(); let t = Date().timeIntervalSince1970; self.went(t - 8000); self.came(t); self.toggleOverview() }, { [self] in String(overview.line.contains("While you were away (2 h 13 min): 1 finished, 1 began to wait for you")) })
        check("once, and not after a moment", "true false", { self.overview.close(); let t = Date().timeIntervalSince1970; self.went(t - 20); self.came(t); self.toggleOverview() }, { [self] in "\(overview.isOpen) \(overview.line.contains("away"))" })
        check("closed again", "false", { self.overview.close() }, { [self] in String(overview.isOpen) })
        check("nobody asks 1Password", "false", {}, { [self] in String(unlock.isVisible) })
        check("now somebody does", "true “busy” asks 1Password|Deploy the release build|deploy.sh → op read op://Team/Api/key", {
            self.unlock.posed = NSRect(x: 500, y: 300, width: 550, height: 221)
            if let h = FileHandle(forWritingAtPath: home + "/.claude/projects/p/0a1b2c3d-0000-4000-8000-000000000006.jsonl") { h.seekToEndOfFile(); h.write(Data("{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"command\":\"x\",\"description\":\"Deploy the release build\"}}]}}\n".utf8)); try? h.close() }
            try? "bash $HOME/deploy.sh 9".write(toFile: home + "/run.0a1b2c3d-0000-4000-8000-000000000006", atomically: true, encoding: .utf8)
            Service.run(["send", String(n("busy")), "--force", "--no-enter", "x"])
        }, { [self] in "\(unlock.isVisible) \(unlock.words)" })
        check("a picture of it", "true", { self.posed = nil; shot("unlock", self.unlock.number); DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.posed = true } }, { [self] in String(posed == true) })
        check("of a private one only who", "true “busy” asks 1Password", { Service.edit("set", ["id": self.world.layout.tab(with: n("busy"))!.id, "private": true]) }, { [self] in "\(unlock.isVisible) \(unlock.words)" })
        check("over, and it is gone", "false", {}, { [self] in String(unlock.isVisible) })

        var i = 0
        func go() {
            guard i < steps.count else {
                print("overview: " + (bad == 0 ? "all \(steps.count) right" : "\(bad) wrong"))
                return void(fflush(stdout))
            }
            let (what, want, act, see) = steps[i], t = CACurrentMediaTime()
            i += 1
            act()
            func look() {
                let got = see()
                if got != want, CACurrentMediaTime() - t < 10 { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: look) }
                if got != want { bad += 1 }
                print(got == want ? "ok " : "BAD", what.padding(toLength: 36, withPad: " ", startingAt: 0), got, got == want ? "" : "  wanted " + want)
                fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: go)
            }
            look()
        }
        go()
    }

    /// The first that waits, in the small window, for a screenshot.
    func tryPeek() {
        if let s = world.sessions.first(where: { !$0.doing.blocked }) { select(session: s.id) }
        answerNext()
        style.open()
        print("window", peek.windowNumber, style.number)
        fflush(stdout)
    }

    /// Lets the updater do its work, and says who runs.
    /// Quits for good the way a person does; tests/quit.sh looks at what is left.
    func tryQuit() {
        palette.open(commandPage(), over: window)
        palette.type("quit completely")
        palette.press()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
            func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
            let views = window.attachedSheet?.contentView.map(all) ?? []
            for t in views.compactMap({ ($0 as? NSTextField)?.stringValue }) where !t.isEmpty { print("asks:", t) }
            fflush(stdout)
            views.compactMap { $0 as? NSButton }.first { $0.title == "Quit" }?.performClick(nil)
        }
    }

    func tryUpdate() {
        guard Controller.test == "update" else { return }
        window.orderOut(nil)
        NSLog("gmux-test runs %@ background %@ sessions %d", Updater.version, String(Updater.background), world.sessions.count)
    }

    /// The header in different situations, one after the other, for screenshots.
    func tryHeader() {
        func n(_ s: String) -> Int { world.sessions.first { $0.name == s }?.id ?? 0 }
        let wide = window.frame
        let all: [(String, () -> Void)] = [
            ("approval", { self.select(session: n("orbit")); Service.run(["send", String(n("orbit")), "--force", "\\033]7501;state=blocked:kind=permission:msg=QmFzaDogbnBtIHB1Ymxpc2ggLS1hY2Nlc3MgcHVibGlj\\007"]) }), ("group", { self.select(session: n("api")) }), ("working", { self.select(session: n("gmux")) }), ("shell", { self.select(session: n("notes")) }),
            ("narrow", { self.select(session: n("shop")); self.window.setFrame(NSRect(x: wide.minX, y: wide.minY, width: 640, height: 420), display: true) }),
            ("bare", { self.window.setFrame(wide, display: true); self.window.contentViewController.map { ($0 as! NSSplitViewController).splitViewItems[0].isCollapsed = true } }),
            ("empty", { Service.edit("add_space", ["name": "Fresh"]) { if let id = $0 { self.go(id) } } }),
        ]
        for (i, a) in all.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6, execute: a.1)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6 + 0.9) { print("shot", a.0, self.window.windowNumber); fflush(stdout) }
        }
    }

    /// Every state of an update, one after the other, for screenshots.
    func tryAbout() {
        about()
        let all: [Updater.Phase] = [.checking, .loading("9.9.9", 4_300_000, 11_800_000), .verifying("9.9.9"), .ready("9.9.9"), .current, .failed("The Internet connection appears to be offline.")]
        for (i, p) in all.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.8) { self.updater.phase = p }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.8 + 1.1) { print("shot", i, self.info.number); fflush(stdout) }
        }
    }

    /// What Claude has on its screen when it asks, for a made-up one.
    static func prompt(_ kind: String) -> String {
        let line = String(repeating: "─", count: 60), dots = String(repeating: "╌", count: 60)
        let (state, l): (String, [String]) = switch kind {
        case "question": ("question:msg=\(Data("Where should the cart be kept?".utf8).base64EncodedString())", [line, "", "  Where should the cart be kept between visits?", "", "  ❯ 1. In the browser", "       Quick, but every device has its own", "    2. On the account", "       Needs a login, and is there everywhere", "    3. Both, joined at login", "       The most work", "    4. Type something else", "", "  enter to select"])
        case "change": ("permission:msg=\(Data("Update: limits.ts".utf8).base64EncodedString())", [line, " Edit file", " src/limits.ts", dots, " 1  export const limits = {", " 2 -  perMinute: 60,", " 2 +  perMinute: 120,", " 3 +  burst: 20,", " 4  }", dots, " Do you want to make this edit to limits.ts?", " ❯ 1. Yes", "   2. Yes, and switch to accept edits for this session (shift+tab)", "   3. No", "", " esc to cancel"])
        default: ("permission:msg=\(Data("Bash: npm publish".utf8).base64EncodedString())", [line, " Bash command", " Publish version 2.4.0", dots, " npm publish --access public", dots, " Do you want to proceed?", " ❯ 1. Yes", "   2. Yes, and don’t ask again for: npm publish", "   3. No", "", " esc to cancel"])
        }
        return "\\033[2J\\033[H" + l.joined(separator: "\\r\\n") + "\\033]7501;state=blocked:kind=\(state)\\007"
    }

    /// The real sensor, for a moment: its sign in the glass, and gone with the tab.
    func tryTouch() {
        let ids = world.sessions.map(\.id)
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        select(session: ids[0])
        at(0.5) { self.lockTab() }
        at(2) { print("shot touch", self.window.windowNumber, "listens", self.stage.veil.listens, "sign", self.stage.veil.room); fflush(stdout) }
        at(3.5) { self.select(session: ids[1]) }
        at(4.5) { print("left", self.stage.locked, self.stage.veil.listens); fflush(stdout) }
        at(5) { self.select(session: ids[0]); self.unlocked(self.tab!.id) }
        at(5.5) { print("shot last", self.stage.locked, self.stage.veil.listens); fflush(stdout) }
    }

    /// For scripts/shots.py, which made the sessions.
    func tryShots() {
        func id(_ n: String) -> Int { world.sessions.first { $0.name == n }?.id ?? 0 }
        let all: [(String, () -> Int, () -> Void)] = [
            ("ready", { 0 }, { self.select(session: id("checkout")) }), ("1-window", { self.window.windowNumber }, {}),
            ("2-card", { self.card.number }, { if let s = self.session(id("release")) { self.card.offer(s) {} } }),
            ("3-palette", { self.palette.window.windowNumber }, { self.card.close(); self.palette.open(self.commandPage(), over: self.window); self.palette.type("split") }),
            ("4-private", { self.window.windowNumber }, { self.palette.close(); self.select(session: id("payroll")); self.lockTab() }),
            ("5-menu", { self.menus.number }, { self.select(session: id("checkout")); if let t = self.tab { self.sidebar.poke(t.id) } }),
            ("quick", { 0 }, { self.menus.close(); self.quick.toggle() }),
            // Not the shell of whoever takes the pictures.
            ("shell", { 0 }, { if let q = self.quick.session { Service.run(["send", String(q), "exec /bin/zsh"]) } }),
            ("6-quick", { self.quick.windowNumber }, { if let q = self.quick.session { Service.run(["send", String(q), "clear; git status -s; git log --oneline"]) } }),
            ("7-help", { self.manual.number }, { self.quick.leave(); self.manual.open("keys", .keyboard) }),
            ("last", { 0 }, {}),
        ]
        for (i, a) in all.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2.5, execute: a.2)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2.5 + 1.8) { print("shot", a.0, a.1()); fflush(stdout) }
        }
    }

    /// Everything that pops up, for screenshots.
    func tryPop() {
        func made() -> Session? { world.sessions.first { $0.name == "gmux" } }
        func ask(_ k: String) { if let s = made() { DispatchQueue.global().async { Service.run(["send", String(s.id), "--force", Controller.prompt(k)]) } } }
        func wait(_ f: @escaping (Session) -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if let s = made() { f(s) } } }
        let all: [(String, () -> Void)] = [
            ("palette", { self.palette.open(self.commandPage(), over: self.window) }), ("typed", { self.palette.type("split") }), ("picker", { self.palette.open(self.newPage(), over: self.window) }),
            ("settings", { self.palette.open(self.settingsPage(), over: self.window) }), ("pink", { self.palette.close(); if let s = self.current { Service.edit("set", ["id": s.id, "color": "pink"]) } }), ("again", { self.palette.open(self.commandPage(), over: self.window) }),
            ("name", { self.palette.close(); self.style.open(); if let s = self.world.sessions.first(where: { $0.name == "orbit" }) { Service.run(["send", String(s.id), "--force", "\\033]7501;state=blocked:kind=permission:msg=QmFzaDogbnBtIHB1Ymxpc2ggLS1hY2Nlc3MgcHVibGlj\\007Bash: npm publish --access public\\n\\n  1. Yes\\n  2. No"]) } }), ("peek", { self.style.press(#selector(NSResponder.cancelOperation(_:))); self.answerNext() }), ("find", { self.peek.close(); self.find(); self.stage.find("a") }),
            ("card", { self.stage.search.close(); ask("command"); wait { self.card.offer($0) {} } }), ("change", { ask("change") }), ("question", { ask("question") }), ("words", { self.card.press(4) }),
            ("quick", { self.card.close(); self.quick.toggle() }), ("menu", { self.quick.leave(); if let s = made(), let t = self.world.layout.tab(with: s.id) { self.sidebar.poke(t.id) } }), ("menu2", { if let g = self.world.layout.spaces[0].items.first(where: \.group) { self.menuGroup(g) } }), ("note", { self.menus.close(); self.card.note.show("Nobody needs an answer", "2 working  ·  11 idle", self.tint) }),
            ("open", { if let s = made() { Service.run(["send", String(s.id), "--force", "\\033[2J\\033[H" + (1...30).map { "\\033[3\($0 % 8)m\($0) the password of customer number \($0 * 7919) is \"hunter\($0)\", do not tell anybody" }.joined(separator: "\\r\\n")]); self.select(session: s.id) } }), ("private", { self.lockTab() }), ("private2", {}), ("last", {}),
        ]
        for (i, a) in all.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6, execute: a.1)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 1.6 + 1) { print("shot", a.0, ["card", "change", "question", "words"].contains(a.0) ? self.card.number : a.0 == "quick" ? self.quick.windowNumber : a.0.hasPrefix("menu") ? self.menus.number : a.0 == "note" ? self.card.note.number : a.0 == "name" ? self.style.number : a.0 == "peek" ? self.peek.windowNumber : ["find", "pink", "open", "private", "private2"].contains(a.0) ? self.window.windowNumber : self.palette.window.windowNumber); fflush(stdout) }
        }
    }

    /// Every page of the help, for screenshots.
    func tryHelp() {
        let all: [(String, Help.Way?)] = Help.catalog.filter { $0.id != "keys" }.map { ($0.id, nil) } + [("keys", .keyboard), ("keys", .list), ("keys", .practice)]
        for (i, p) in all.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2) { self.manual.open(p.0, p.1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2 + 1) { print("shot", self.manual.words.replacingOccurrences(of: " ", with: "-"), self.manual.number); fflush(stdout) }
        }
    }

    /// One kind of use, over and over, for tests/soak-app.py: after each round
    /// what the app holds. It has to level off.
    func trySoak() {
        let env = ProcessInfo.processInfo.environment
        let kind = env["GMUX_SOAK"] ?? "tabs", rounds = Int(env["ROUNDS"] ?? "") ?? 8, secs = Double(env["SECS"] ?? "") ?? 5
        let ids = world.sessions.map(\.id), frame = window.frame
        var n = 0, k = 0
        func held() -> String {
            var i = task_vm_info_data_t(), c = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { _ = task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &c) } }
            var threads: thread_act_array_t?, count = mach_msg_type_number_t()
            task_threads(mach_task_self_, &threads, &count)
            for t in 0..<Int(count) { mach_port_deallocate(mach_task_self_, threads![t]) }
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), vm_size_t(count) * vm_size_t(MemoryLayout<thread_t>.stride))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
            return String(format: "%.1f %d %d %d", Double(i.phys_footprint) / 1048576, files, count, stage.panes.count)
        }
        let steps: [String: () -> Void] = [
            "tabs": { self.select(session: ids[k % ids.count]) },
            "palette": {
                switch k % 5 {
                case 0: self.palette.open(self.commandPage(), over: self.window)
                case 1: self.palette.type("sp")
                case 2: self.palette.open(self.newPage(), over: self.window)
                case 3: self.palette.type("wo")
                default: self.palette.close()
                }
            },
            "peek": {
                let s = self.world.sessions[k / 2 % ids.count]
                if k % 2 == 0 { self.peek.show(s, self.look(s)) } else { self.peek.performClose(nil) }
            },
            "style": { if k % 2 == 0 { self.style.open(.space) } else { self.style.press(#selector(NSResponder.cancelOperation(_:))) } },
            "resize": { self.window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 700 + CGFloat(k * 37 % 500), height: 420 + CGFloat(k * 23 % 300)), display: true) },
            "search": { if k % 3 == 0 { self.stage.find("a") } else if k % 3 == 1 { self.stage.find("1") } else { self.stage.search.close() } },
            // The rest comes from outside.
            "output": {}, "world": {}, "churn": { if let l = self.world.sessions.last { self.select(session: l.id) } }, "idle": {},
        ]
        let pause = ["tabs": 0.03, "peek": 0.12, "palette": 0.03, "churn": 0.1][kind] ?? 0.05
        print("held", held()); fflush(stdout)
        func go(_ end: Double) {
            guard CACurrentMediaTime() < end else {
                n += 1
                print("held", held(), k); fflush(stdout)
                if n == rounds { return }
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { go(CACurrentMediaTime() + secs) }
            }
            steps[kind]!()
            k += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { go(end) }
        }
        go(CACurrentMediaTime() + secs)
    }

    func startTest() {
        let tests: [String: (Double, () -> Void)] = ["latency": (6, measure), "scroll": (6, measureScroll), "picker": (2, tryPicker), "walk": (2, tryWalk), "about": (2, tryAbout), "help": (2, tryHelp), "pop": (4, tryPop), "soak": (3, trySoak), "stall": (3, { Thread.sleep(forTimeInterval: 0.6) }), "header": (2, tryHeader), "update": (0.5, tryUpdate), "quit": (2, tryQuit), "peek": (2, tryPeek), "touch": (2, tryTouch), "shots": (2, tryShots), "cards": (2.5, tryCards), "overview": (2.5, tryOverview), "control": (2, tryControl), "keys": (2, typeKeys)]
        if let (wait, f) = Controller.test.flatMap({ tests[$0] }) { DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: f) }
    }

    /// Start from the picker, stop, stay stopped, start again.
    func tryControl() {
        func say(_ s: String) { print(s, "| status:", Service.status().map { "running, \($0.sessions) sessions" } ?? "stopped", "| list:", world.sessions.count, "| terminals:", stage.panes.count); fflush(stdout) }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        say("before")
        start(Folder("/private/tmp"), .shell, [:])
        after(2) {
            say("picked a folder")
            Service.stop()
            after(2.5) {
                say("stopped")
                Service.start()
                after(1.5) {
                    say("started again")
                    exit(0)
                }
            }
        }
    }
}

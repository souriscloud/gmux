import AppKit
import os

struct Limit: Decodable, Equatable {
    let label: String
    let used: Int
    let resets: Int
}

struct Session: Decodable, Equatable {
    let id: Int
    let name: String
    var title: String
    let cwd: String
    let pid: Int32
    let attached: Bool
    /// Wants someone, and is not muted.
    let attention: Bool
    let state: String?
    var message: String?
    let progress: Int?
    let since: Int?
    let model: String?
    let context: Int?
    let limits: [Limit]?
    var branch: String?
    var changes: Int?
    /// Comes back in its conversation; missing from services that cannot do that.
    let resumes: Bool?
    /// Its agent's last words are a question, though it is not blocked by it.
    var asks: Bool?
    /// The person wants to come back to it.
    var marked: Bool?
    /// When the usage limit resets that it stopped at; 1 if nobody knows, 0 if it did not.
    let limited: Int?
    /// What in it asks 1Password right now, and what that is for.
    var unlock: String?
    var purpose: String?
    /// It asks for a password.
    let secret: Bool?
    let agent: String?
    let running: String?
    /// In a tab that is locked, see `veiled`; never sent.
    var hidden: Bool?

    var doing: Doing { Doing(rawValue: state ?? "") ?? .idle }
}

struct ServiceStatus: Decodable {
    let pid: Int32
    let version: String
    let current: Bool
    let sessions: Int
    let bytes: Int64
    /// It runs, but does not answer.
    var hung: Bool?
    /// Files of the programs behind it, which must stay where they are.
    var uses: [String]?
}

/// Says something that needs no decision, or one that `button` stands for.
/// Never from within a block of the main queue: that would stop everything
/// else in the app until someone has answered.
func tell(_ title: String, _ text: String, _ button: String? = nil, _ done: @escaping () -> Void = {}) {
    if Controller.test != nil { return print("told:", title, text) }
    let a = NSAlert(), w = controller.window!
    a.messageText = title
    a.informativeText = text
    if let button {
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Later")
    }
    if w.isVisible, !w.isMiniaturized { return a.beginSheetModal(for: w) { if button != nil, $0 == .alertFirstButtonReturn { done() } } }
    RunLoop.main.perform {
        NSApp.activate()
        if a.runModal() == .alertFirstButtonReturn, button != nil { done() }
    }
}

/// The app's side of the service: it watches the session list over the
/// socket, and leaves everything else to the `gmux` program in the bundle.
final class Service {
    static let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/gmux")
    var onWorld: (World) -> Void = { _ in }

    static var socketPath: String {
        ProcessInfo.processInfo.environment["GMUX_SOCKET"] ?? NSHomeDirectory() + "/.gmux/gmux.sock"
    }

    /// Held while the person has stopped the service, so watching doesn't start it again.
    private static let running = NSCondition()
    private static var stopped = false

    static var isStopped: Bool { running.withLock { stopped } }

    private static func parse(_ r: (code: Int32, out: String)) -> ServiceStatus? {
        if r.out == "{}" { return nil }
        return (try? JSONDecoder().decode(ServiceStatus.self, from: Data(r.out.utf8))) ?? ServiceStatus(pid: 0, version: "?", current: true, sessions: 0, bytes: 0, hung: true)
    }

    /// None if no service runs. Menus wait for this, so not for long.
    static func status() -> ServiceStatus? {
        let done = DispatchSemaphore(value: 0), box = OSAllocatedUnfairLock<(Int32, String)>(initialState: (-1, ""))
        DispatchQueue.global(qos: .userInteractive).async {
            let r = run(["status"])
            box.withLock { $0 = r }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1.5)
        return parse(box.withLock { $0 })
    }

    static func start() {
        running.withLock {
            stopped = false
            running.broadcast()
        }
    }

    static func stop() {
        running.withLock { stopped = true }
        DispatchQueue.global().async { run(["stop"]) }
    }

    /// Stops it for good. Watching may just have been starting another, so it
    /// looks again before it says yes.
    static func quit(_ done: @escaping (_ ok: Bool) -> Void) {
        running.withLock { stopped = true }
        DispatchQueue.global().async {
            var gone = false
            for _ in 0..<4 where !gone {
                run(["stop"])
                Thread.sleep(forTimeInterval: 0.15)
                gone = status() == nil
            }
            DispatchQueue.main.async { [gone] in
                if !gone { start() }
                done(gone)
            }
        }
    }

    /// Another one in its place; `gentle` only if every program goes on.
    static func restart(gentle: Bool, _ done: @escaping (_ failed: String?) -> Void) {
        DispatchQueue.global().async {
            let r = run(["restart"] + (gentle ? ["--gentle"] : []))
            DispatchQueue.main.async { done(r.code == 0 ? nil : r.out) }
        }
    }

    /// Blocks in read(), so watching costs nothing while nothing happens.
    func watch() {
        Thread.detachNewThread { [weak self] in
            // After an update this version's service takes over from the old
            // one, and the programs go on. One from before 0.8.1 cannot do
            // that and stays for the sake of its sessions, if it has any.
            if let s = Service.status(), !s.current, !(s.hung ?? false), Service.run(["restart", "--gentle"]).code != 0, s.sessions == 0 { Service.run(["stop"]) }
            var tidied = false
            while let self {
                Service.running.withLock { while Service.stopped { Service.running.wait() } }
                // Also starts the service if it is not running.
                let there = Service.run(["ls"], env: Service.terminal).code == 0
                if !tidied, there {
                    tidied = true
                    Service.tidy()
                }
                if there { self.follow() }
                // Another service may be there in a moment, with the same
                // programs: then nothing has happened, see `next`.
                self.broken = true
                if !there || Service.isStopped { DispatchQueue.main.async { self.onWorld(World()) } }
                Thread.sleep(forTimeInterval: there ? 0.1 : 0.5)
            }
        }
    }

    /// Replaced apps go once nothing runs from them any more, see `Updater.kept`.
    private static func tidy() {
        guard let uses = status()?.uses else { return }
        for d in (try? FileManager.default.contentsOfDirectory(atPath: Updater.kept.path)) ?? [] where !uses.contains(where: { $0.contains("/replaced/\(d)/") }) {
            try? FileManager.default.removeItem(at: Updater.kept.appendingPathComponent(d))
        }
    }

    /// Only on the thread that watches: the connection ended since the last
    /// list, and which programs were on that.
    private var broken = false
    private var programs: Set<Int32> = []

    /// Asks over the socket without starting a program; nothing if there is no service.
    static func ask(_ request: [String: Any], _ done: @escaping ([String: Any]?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var r: [String: Any]?
            if let fd = open(), let b = try? JSONSerialization.data(withJSONObject: request) {
                defer { close(fd) }
                var t = timeval(tv_sec: 8, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
                let frame = [1] + withUnsafeBytes(of: UInt32(b.count).littleEndian, Array.init) + Array(b)
                if write(fd, frame, frame.count) == frame.count, let head = read(fd, 5), head[0] == 10 {
                    let n = Int(head[1]) | Int(head[2]) << 8 | Int(head[3]) << 16 | Int(head[4]) << 24
                    r = read(fd, n).flatMap { try? JSONSerialization.jsonObject(with: Data($0)) } as? [String: Any]
                }
            }
            DispatchQueue.main.async { [r] in done(r) }
        }
    }

    private static func open() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(Service.socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { close(fd); return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        return fd
    }

    private func follow() {
        guard let fd = Service.open() else { return }
        defer { close(fd) }
        let body = Array(#"{"do":"watch"}"#.utf8)
        let frame: [UInt8] = [1, UInt8(body.count), 0, 0, 0] + body
        guard write(fd, frame, frame.count) == frame.count else { return }
        // This never ends, so nothing would ever be released without a pool.
        while autoreleasepool(invoking: { next(fd) }) {}
    }

    /// The newest list, until the window has got round to it.
    private let latest = OSAllocatedUnfairLock<World?>(initialState: nil)

    private func next(_ fd: Int32) -> Bool {
        guard let head = Service.read(fd, 5) else { return false }
        let len = Int(head[1]) | Int(head[2]) << 8 | Int(head[3]) << 16 | Int(head[4]) << 24
        guard let data = Service.read(fd, len) else { return false }
        guard head[0] == 14, let w = Service.world(Data(data)) else { return true }
        let now = Set(w.sessions.map(\.pid))
        if broken, programs.isDisjoint(with: now) { DispatchQueue.main.async { self.onWorld(World()) } }
        (broken, programs) = (false, now)
        let waiting = latest.withLock { l in
            defer { l = w }
            return l != nil
        }
        // One that has not been looked at yet is replaced, not queued.
        if !waiting {
            DispatchQueue.main.async { [self] in
                if let w = latest.withLock({ l in defer { l = nil }; return l }) { onWorld(w) }
            }
        }
        return true
    }

    private static func world(_ d: Data) -> World? {
        if let w = try? JSONDecoder().decode(World.self, from: d) { return w }
        // A service from before there were spaces: all in one, until it is restarted.
        guard let old = try? JSONDecoder().decode([Session].self, from: d) else { return nil }
        let items = old.map { Item(id: $0.id, group: false, name: "", color: "", mute: "", collapsed: false, tabs: [], root: Node(id: 0, session: $0.id, down: false, ratio: 0, parts: [])) }
        return World(sessions: old, layout: Layout(spaces: [Space(id: 0, name: "Home", icon: "house.fill", color: "blue", folder: "", env: [:], mute: "", items: items)]))
    }

    /// Changes run one after the other, in the order they were made.
    private static let changes = DispatchQueue(label: "gmux.changes", qos: .userInitiated)

    static func change(_ args: [String], _ done: @escaping (Int?) -> Void = { _ in }) {
        changes.async {
            let r = run(args)
            DispatchQueue.main.async {
                if r.code == 0 { return done(Int(r.out)) }
                // It went by itself just before; that is what was wanted.
                if ["seen", "kill"].contains(args[0]), r.out.contains("no session") { return }
                tell("That did not work", r.out)
            }
        }
    }

    static func edit(_ op: String, _ fields: [String: Any?], _ done: @escaping (Int?) -> Void = { _ in }) {
        var e = fields.compactMapValues { $0 }
        e["op"] = op
        change(["edit", String(decoding: try! JSONSerialization.data(withJSONObject: e), as: UTF8.self)], done)
    }

    private static func read(_ fd: Int32, _ count: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, count - got) }
            if n <= 0 { return nil }
            got += n
        }
        return buf
    }

    @discardableResult
    static func run(_ args: [String], env: [String: String] = [:]) -> (code: Int32, out: String) {
        let p = Process(), out = Pipe()
        p.executableURL = tool
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "cannot run \(tool.path)") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static var terminal: [String: String] {
        let resources = Bundle.main.resourcePath ?? ""
        return [
            "TERM": "xterm-256color", "TERMINFO": resources + "/terminfo", "COLORTERM": "truecolor",
            "TERM_PROGRAM": "ghostty", "TERM_PROGRAM_VERSION": "1.4.0", "GHOSTTY_RESOURCES_DIR": resources + "/ghostty",
            "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8",
        ]
    }

    /// Starts a login shell in the folder, running the agent in it.
    static func new(in folder: String, agent: Agent, size: String?, place: [String: Any], task: String = "") -> (code: Int32, out: String) {
        start()
        let place = String(decoding: try! JSONSerialization.data(withJSONObject: place), as: UTF8.self)
        return run(["new", "-C", folder, "--place", place, "--agent", agent.rawValue] + (size.map { ["--size", $0] } ?? []) + (task.isEmpty ? [] : ["--prompt", task]), env: terminal)
    }
}

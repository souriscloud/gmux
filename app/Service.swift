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
    let title: String
    let cwd: String
    let pid: Int32
    let attached: Bool
    /// Wants someone, and is not muted.
    let attention: Bool
    let state: String?
    let message: String?
    let progress: Int?
    let since: Int?
    let model: String?
    let context: Int?
    let limits: [Limit]?
    let branch: String?
    let changes: Int?
    /// Comes back in its conversation; missing from services that cannot do that.
    let resumes: Bool?
    /// It asks for a password.
    let secret: Bool?
    let agent: String?
    let running: String?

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

    static func stop(thenStart: Bool = false) {
        running.withLock { stopped = true }
        DispatchQueue.global().async {
            run(["stop"])
            if thenStart { start() }
        }
    }

    /// Blocks in read(), so watching costs nothing while nothing happens.
    func watch() {
        Thread.detachNewThread { [weak self] in
            // After an update the old service keeps running for the sake of its
            // sessions. With none, nothing is lost by replacing it.
            let s = Service.status()
            if let s, !s.current, s.sessions == 0, !(s.hung ?? false) { Service.run(["stop"]) }
            // An old service needs the copy it came from, see `Updater.kept`.
            if s.map({ !($0.hung ?? false) && ($0.current || $0.sessions == 0) }) ?? true { try? FileManager.default.removeItem(at: Updater.kept) }
            while let self {
                Service.running.withLock { while Service.stopped { Service.running.wait() } }
                // Also starts the service if it is not running.
                Service.run(["ls"], env: Service.terminal)
                self.follow()
                DispatchQueue.main.async { self.onWorld(World()) }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    private func follow() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = Array(Service.socketPath.utf8)
        guard path.count < MemoryLayout.size(ofValue: addr.sun_path) else { return }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path) }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return }
        let body = Array(#"{"do":"watch"}"#.utf8)
        let frame: [UInt8] = [1, UInt8(body.count), 0, 0, 0] + body
        guard write(fd, frame, frame.count) == frame.count else { return }
        // This never ends, so nothing would ever be released without a pool.
        while autoreleasepool(invoking: { next(fd) }) {}
    }

    /// The newest list, until the window has got round to it.
    private let latest = OSAllocatedUnfairLock<World?>(initialState: nil)

    private func next(_ fd: Int32) -> Bool {
        guard let head = read(fd, 5) else { return false }
        let len = Int(head[1]) | Int(head[2]) << 8 | Int(head[3]) << 16 | Int(head[4]) << 24
        guard let data = read(fd, len) else { return false }
        guard head[0] == 14, let w = Service.world(Data(data)) else { return true }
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

    private func read(_ fd: Int32, _ count: Int) -> [UInt8]? {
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
            "TERM": "xterm-ghostty", "TERMINFO": resources + "/terminfo", "COLORTERM": "truecolor",
            "TERM_PROGRAM": "ghostty", "TERM_PROGRAM_VERSION": "1.4.0", "GHOSTTY_RESOURCES_DIR": resources + "/ghostty",
            "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8",
        ]
    }

    /// Starts a login shell in the folder, running the agent in it.
    static func new(in folder: String, agent: Agent, size: String?, place: [String: Any]) -> (code: Int32, out: String) {
        start()
        let place = String(decoding: try! JSONSerialization.data(withJSONObject: place), as: UTF8.self)
        return run(["new", "-C", folder, "--place", place, "--agent", agent.rawValue] + (size.map { ["--size", $0] } ?? []), env: terminal)
    }
}

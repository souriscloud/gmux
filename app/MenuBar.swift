import AppKit
import ServiceManagement

/// The item in the menu bar: what runs in the background, and a way to stop it.
/// It stays when the window is closed.
final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private weak var controller: Controller?

    init(_ c: Controller) {
        controller = c
        super.init()
        item.button?.image = Mark.image()
        let m = NSMenu()
        m.delegate = self
        item.menu = m
    }

    private var shown = 0
    func update(waiting: Int) {
        guard waiting != shown else { return }
        shown = waiting
        item.button?.image = Mark.image(waiting: waiting)
    }

    func menuNeedsUpdate(_ m: NSMenu) { fill(m) }

    func fill(_ m: NSMenu) {
        m.removeAllItems()
        guard let c = controller else { return }
        func add(_ t: String, _ a: Selector?, _ target: AnyObject? = nil, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: "")
            i.target = target ?? self
            i.tag = tag
            m.addItem(i)
            return i
        }
        let s = Service.status()
        if s?.hung ?? false {
            _ = add("The service is not answering", nil)
        } else if let s {
            let size = ByteCountFormatter.string(fromByteCount: s.bytes, countStyle: .memory)
            _ = add("Service running · \(s.sessions) session\(s.sessions == 1 ? "" : "s") · \(size)", nil)
        } else {
            _ = add("Service stopped", nil)
        }
        for space in c.world.layout.spaces where !space.sessions.isEmpty {
            m.addItem(.separator())
            m.addItem(.sectionHeader(title: space.name))
            for x in space.sessions.compactMap(c.session) {
                let i = add("\(x.name) — \(x.detail.prefix(50))", #selector(open(_:)), tag: x.id)
                i.image = x.kind.badge(16)
                if x.doing.blocked {
                    // With the option key held.
                    let a = add("Answer \(x.name) in a Small Window", #selector(answer(_:)), tag: x.id)
                    a.image = i.image
                    a.isAlternate = true
                    a.keyEquivalentModifierMask = .option
                }
                if x.attention || x.doing == .working { i.badge = NSMenuItemBadge(string: x.doing.words) }
            }
        }
        m.addItem(.separator())
        _ = add("New Session…", #selector(new))
        _ = add("Show gmux", #selector(show))
        _ = add("Settings…", #selector(settings))
        if !c.world.sessions.isEmpty { _ = add("End All Sessions…", #selector(endAll)) }
        m.addItem(.separator())
        if let s {
            if s.hung ?? false { _ = add("Restart Service, Programs Go On", #selector(revive)) }
            if !s.current { _ = add("Restart Service to Finish Updating…", #selector(restart)) }
            _ = add(s.sessions > 0 ? "Stop Service…" : "Stop Service", #selector(stop))
        } else {
            _ = add("Start Service", #selector(start))
        }
        add("Open at Login", #selector(login)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        if case let .loading(v, done, all) = c.updater.phase, all > 0 { _ = add("Downloading gmux \(v)… \(done * 100 / all) %", #selector(Controller.about), c) } else if c.updater.phase.busy { _ = add("Checking for Updates…", #selector(Controller.about), c) } else if let v = c.updater.ready?.version { _ = add("Restart gmux to Update to \(v)", #selector(Controller.updateNow), c) } else { _ = add("Check for Updates… (\(Updater.version))", #selector(Controller.checkForUpdates), c) }
        _ = add("About gmux", #selector(Controller.about), c)
        m.addItem(.separator())
        _ = add("Quit gmux, Keep Sessions Running", #selector(quit))
        _ = add("Quit gmux Completely…", #selector(Controller.quitCompletely), c)
    }

    @objc private func open(_ i: NSMenuItem) { controller?.present(i.tag) }
    @objc private func answer(_ i: NSMenuItem) { controller?.answer(i.tag) }
    @objc private func show() { controller?.present(nil) }
    @objc private func new() { controller?.newSession() }
    @objc private func settings() { controller?.settings() }
    @objc private func endAll() { controller?.endAll() }
    @objc private func start() { Service.start() }
    @objc private func quit() { controller?.reallyQuit() }

    @objc private func login() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    private func confirmed(_ title: String, _ button: String) -> Bool {
        let live = controller?.world.sessions ?? []
        if live.isEmpty { return true }
        let back = controller?.world.layout.on("resume") ?? false && live.allSatisfy { $0.resumes != nil }
        NSApp.activate()
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = (back ? "The programs stop now. When the service starts again, agents reopen in their conversations and shells in their folders; other programs do not start again.\n\n" : "This ends every session and stops the programs in them:\n\n") + live.map { "• " + $0.name + ($0.doing == .working ? " (working)" : "") }.joined(separator: "\n")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: button).hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }

    @objc private func stop() { if confirmed("Stop the gmux service?", "Stop") { Service.stop() } }
    @objc private func revive() { Service.restart(gentle: false) { if let e = $0 { tell("The service could not be restarted", e) } } }
    @objc private func restart() {
        Service.restart(gentle: true) { [self] in
            guard let e = $0 else { return }
            // One from before 0.8.1 has no way to pass its programs on.
            guard e.contains("bad request") else { return tell("Not right now", e) }
            if confirmed("Restart the gmux service?", "Restart") { Service.restart(gentle: false) { if let e = $0 { tell("The service could not be restarted", e) } } }
        }
    }
}

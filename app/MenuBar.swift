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
        item.button?.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: "gmux")
        item.button?.imagePosition = .imageLeading
        let m = NSMenu()
        m.delegate = self
        item.menu = m
    }

    func update(waiting: Int) { item.button?.title = waiting > 0 ? " \(waiting)" : "" }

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
        if let s {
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
            if !s.current { _ = add("Restart Service to Finish Updating…", #selector(restart)) }
            _ = add(s.sessions > 0 ? "Stop Service and End All Sessions…" : "Stop Service", #selector(stop))
        } else {
            _ = add("Start Service", #selector(start))
        }
        add("Open at Login", #selector(login)).state = SMAppService.mainApp.status == .enabled ? .on : .off
        m.addItem(.separator())
        _ = add("Quit gmux, Keep Sessions Running", #selector(quit))
    }

    @objc private func open(_ i: NSMenuItem) { controller?.present(i.tag) }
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
        NSApp.activate()
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = "This ends every session and stops the programs in them:\n\n" + live.map { "• " + $0.name + ($0.doing == .working ? " (working)" : "") }.joined(separator: "\n")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: button).hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }

    @objc private func stop() { if confirmed("Stop the gmux service?", "Stop and End Sessions") { Service.stop() } }
    @objc private func restart() { if confirmed("Restart the gmux service?", "Restart and End Sessions") { Service.stop(thenStart: true) } }
}

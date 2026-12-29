import AppKit
import GhosttyKit

/// Ghostty's engine: one per app. It draws; the service owns the programs.
final class Ghostty {
    static let shared = Ghostty()
    private(set) var app: ghostty_app_t!
    private var config: ghostty_config_t!
    /// The settings as they apply now.
    private var seen: ghostty_config_t?
    /// Ghostty actions the window handles (new tab, go to tab, …).
    /// Search in a terminal: asked for, how many, which one.
    var onSearch: (TerminalView, Int?, Int?) -> Void = { _, _, _ in }
    var onAction: (ghostty_action_s) -> Bool = { _ in false }

    /// Lines above the screen, the same as the service keeps.
    private var lines = Ghostty.saved()

    /// For terminals from now on; those that are open keep what they have.
    func keep(_ n: Int) {
        guard n != lines else { return }
        lines = n
        reload()
    }

    /// Reads the person's file again, for the open terminals too; says what is wrong in it.
    @discardableResult
    func reload() -> String? {
        guard let new = Ghostty.settings(lines) else { return nil }
        let old = config
        config = new
        ghostty_app_update_config(app, new)
        if let old { ghostty_config_free(old) }
        return ghostty_config_diagnostics_count(new) == 0 ? nil : ghostty_config_get_diagnostic(new, 0).message.map { String(cString: $0) }
    }

    /// Before the service has said anything.
    private static func saved() -> Int {
        struct File: Decodable { var history: Int? }
        let f = ((Service.socketPath as NSString).deletingPathExtension as NSString).appendingPathExtension("layout.json")!
        return FileManager.default.contents(atPath: f).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.history ?? Layout().lines
    }

    private static func settings(_ lines: Int) -> ghostty_config_t? {
        let config = ghostty_config_new()
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        // Ours last. `direct:` skips a shell for every terminal; the
        // session to show is in GMUX_ATTACH.
        let ours = NSTemporaryDirectory() + "gmux-ghostty.conf"
        let text = """
        command = \(ProcessInfo.processInfo.environment["GMUX_TEST_COMMAND"] ?? "direct:\(Service.tool.path) attach")
        shell-integration = none
        wait-after-command = false
        confirm-close-surface = false
        abnormal-command-exit-runtime = 0
        scrollback-limit-lines = \(lines)
        scrollback-limit-bytes = unlimited
        scrollback-compression = true
        """
        try? text.write(toFile: ours, atomically: true, encoding: .utf8)
        ghostty_config_load_file(config, ours)
        ghostty_config_finalize(config)
        return config
    }

    private init() {
        setenv("GHOSTTY_RESOURCES_DIR", Bundle.main.resourcePath! + "/ghostty", 1)
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else { fatalError("ghostty_init") }
        config = Ghostty.settings(lines)

        var rt = ghostty_runtime_config_s()
        rt.supports_selection_clipboard = false
        rt.wakeup_cb = { _ in DispatchQueue.main.async { ghostty_app_tick(Ghostty.shared.app) } }
        rt.action_cb = { _, target, action in Ghostty.action(target, action) }
        rt.read_clipboard_cb = { user, _, state, mimes, count, _ in
            guard let view = Ghostty.view(user), let surface = view.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
            let wants = (0..<count).contains { i in mimes?[i].map { String(cString: $0).hasPrefix("text/plain") } ?? false }
            guard wants, let s = Ghostty.paths(.general) ?? NSPasteboard.general.string(forType: .string) else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            Ghostty.complete(surface, s, state, confirmed: false)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
        rt.confirm_read_clipboard_cb = { user, confirm, state, request in
            guard let view = Ghostty.view(user), let surface = view.surface else { return }
            // Only a paste the person made themselves; programs may not read the clipboard yet.
            guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let s = Ghostty.paths(.general) ?? NSPasteboard.general.string(forType: .string) else {
                return ghostty_surface_deny_clipboard_request(surface, state)
            }
            let ask = NSAlert()
            ask.window.identifier = Controller.personal
            ask.messageText = "Paste this text?"
            ask.informativeText = "It could run commands:\n\n" + s.prefix(500)
            ask.addButton(withTitle: "Paste")
            ask.addButton(withTitle: "Cancel")
            let yes = ask.runModal() == .alertFirstButtonReturn
            // Its session may have ended while this was asked.
            guard view.surface == surface else { return }
            if yes {
                Ghostty.complete(surface, s, state, confirmed: true)
            } else {
                ghostty_surface_deny_clipboard_request(surface, state)
            }
        }
        rt.write_clipboard_cb = { _, _, contents, count, _ in
            guard let contents else { return }
            for i in 0..<count where String(cString: contents[i].mime).hasPrefix("text/plain") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Ghostty.string(contents[i]), forType: .string)
                return
            }
        }
        rt.close_surface_cb = { user, _ in
            guard let view = Ghostty.view(user) else { return }
            DispatchQueue.main.async { view.onClose() }
        }
        app = ghostty_app_new(&rt, config)
        if app == nil { fatalError("ghostty_app_new") }
    }

    /// The window is always dark, so of a theme with two sides the dark one.
    /// Before anything asks for a colour; not in `init`, as this calls back.
    func darken() { ghostty_app_set_color_scheme(app, GHOSTTY_COLOR_SCHEME_DARK) }

    /// As in the person's Ghostty config, see-through if that is.
    var background: NSColor {
        if let colour { return colour }
        let c: ghostty_config_color_s = value("background", ghostty_config_color_s()), opacity: Double = value("background-opacity", 1.0)
        let new = NSColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: opacity)
        colour = new
        return new
    }
    /// Until the settings are read again.
    private var colour: NSColor?

    /// Behind white text, whatever the terminals look like.
    var dark: NSColor {
        let b = background
        return 0.3 * b.redComponent + 0.59 * b.greenComponent + 0.11 * b.blueComponent < 0.5 ? b : NSColor(white: 0.13, alpha: 1)
    }

    /// Files on a pasteboard as a shell wants to read them.
    static func paths(_ p: NSPasteboard) -> String? {
        guard let all = p.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !all.isEmpty else { return nil }
        let names = all.map(\.path)
        guard names.allSatisfy({ $0.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7f } }) else { return nil }
        return names.map { n in n.reduce(into: "") { r, c in
            if " \\()[]{}<>\"'`!#$&;|*?~".contains(c) { r.append("\\") }
            r.append(c)
        } }.joined(separator: " ")
    }

    func value<T>(_ key: String, _ initial: T) -> T {
        var v = initial
        _ = ghostty_config_get(seen ?? config, &v, key, UInt(key.utf8.count))
        return v
    }

    private static func string(_ c: ghostty_clipboard_content_s) -> String {
        String(decoding: UnsafeRawBufferPointer(start: c.data, count: Int(c.len)), as: UTF8.self)
    }

    private static func complete(_ surface: ghostty_surface_t, _ text: String, _ state: UnsafeMutableRawPointer?, confirmed: Bool) {
        "text/plain".withCString { mime in
            text.withCString { data in
                var content = ghostty_clipboard_content_s(mime: mime, data: data, len: numericCast(text.utf8.count))
                withUnsafePointer(to: &content) { p in
                    var done = ghostty_clipboard_complete_s(contents: p, contents_len: 1, available: nil, available_len: 0, confirmed: confirmed, remember: false)
                    ghostty_surface_complete_clipboard_request(surface, &done, state)
                }
            }
        }
    }

    private static func view(_ user: UnsafeMutableRawPointer?) -> TerminalView? {
        user.map { Unmanaged<TerminalView>.fromOpaque($0).takeUnretainedValue() }
    }

    private static func action(_ target: ghostty_target_s, _ action: ghostty_action_s) -> Bool {
        if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG, action.action.reload_config.soft {
            // The same settings, seen for another colour scheme.
            if target.tag == GHOSTTY_TARGET_SURFACE { ghostty_surface_update_config(target.target.surface, shared.config) } else { ghostty_app_update_config(shared.app, shared.config) }
            return true
        }
        if action.tag == GHOSTTY_ACTION_RELOAD_CONFIG {
            DispatchQueue.main.async { controller.reloadGhostty() }
            return true
        }
        if action.tag == GHOSTTY_ACTION_CONFIG_CHANGE {
            if target.tag == GHOSTTY_TARGET_APP, let c = ghostty_config_clone(action.action.config_change.config) {
                if let old = shared.seen { ghostty_config_free(old) }
                shared.seen = c
                shared.colour = nil
            }
            return true
        }
        if action.tag == GHOSTTY_ACTION_MOUSE_SHAPE {
            (action.action.mouse_shape == GHOSTTY_MOUSE_SHAPE_TEXT ? NSCursor.iBeam : action.action.mouse_shape == GHOSTTY_MOUSE_SHAPE_POINTER ? .pointingHand : .arrow).set()
            return true
        }
        if action.tag == GHOSTTY_ACTION_OPEN_URL {
            let u = action.action.open_url
            let s = String(decoding: UnsafeRawBufferPointer(start: u.url, count: Int(u.len)), as: UTF8.self)
            // Always taken: what is not, Ghostty gives to `open`, which starts programs.
            let from = target.tag == GHOSTTY_TARGET_SURFACE ? view(ghostty_surface_userdata(target.target.surface))?.session : nil
            DispatchQueue.main.async { Links.open(s, in: from.flatMap(controller.session)?.cwd ?? "/", controller.tint) }
            return true
        }
        if action.tag == GHOSTTY_ACTION_SET_TITLE, target.tag == GHOSTTY_TARGET_SURFACE, let t = action.action.set_title.title {
            // The connector says when the session's picture is complete.
            if String(cString: t) == "gmux:ready" { view(ghostty_surface_userdata(target.target.surface))?.ready() }
            return true
        }
        if action.tag == GHOSTTY_ACTION_RING_BELL { return true }       // the service hears it
        if target.tag == GHOSTTY_TARGET_SURFACE, let v = view(ghostty_surface_userdata(target.target.surface)) {
            switch action.tag {
            case GHOSTTY_ACTION_START_SEARCH: DispatchQueue.main.async { shared.onSearch(v, nil, nil) }
            case GHOSTTY_ACTION_SEARCH_TOTAL: let n = Int(action.action.search_total.total); DispatchQueue.main.async { shared.onSearch(v, n, nil) }
            case GHOSTTY_ACTION_SEARCH_SELECTED: let n = Int(action.action.search_selected.selected); DispatchQueue.main.async { shared.onSearch(v, nil, n) }
            case GHOSTTY_ACTION_END_SEARCH: break
            default: return shared.onAction(action)
            }
            return true
        }
        return shared.onAction(action)
    }
}

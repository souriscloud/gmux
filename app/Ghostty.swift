import AppKit
import GhosttyKit

/// Ghostty's engine: one per app. It draws; the service owns the programs.
final class Ghostty {
    static let shared = Ghostty()
    private(set) var app: ghostty_app_t!
    private var config: ghostty_config_t!
    /// Ghostty actions the window handles (new tab, go to tab, …).
    /// Search in a terminal: asked for, how many, which one.
    var onSearch: (TerminalView, Int?, Int?) -> Void = { _, _, _ in }
    var onAction: (ghostty_action_s) -> Bool = { _ in false }

    private init() {
        setenv("GHOSTTY_RESOURCES_DIR", Bundle.main.resourcePath! + "/ghostty", 1)
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else { fatalError("ghostty_init") }
        config = ghostty_config_new()
        ghostty_config_load_default_files(config)
        ghostty_config_load_recursive_files(config)
        // Ours last. `direct:` skips login and a shell for every terminal; the
        // session to show is in GMUX_ATTACH.
        let ours = NSTemporaryDirectory() + "gmux-ghostty.conf"
        let text = """
        command = \(ProcessInfo.processInfo.environment["GMUX_TEST_COMMAND"] ?? "direct:\(Service.tool.path) attach")
        shell-integration = none
        wait-after-command = false
        confirm-close-surface = false
        """
        try? text.write(toFile: ours, atomically: true, encoding: .utf8)
        ghostty_config_load_file(config, ours)
        ghostty_config_finalize(config)

        var rt = ghostty_runtime_config_s()
        rt.supports_selection_clipboard = false
        rt.wakeup_cb = { _ in DispatchQueue.main.async { ghostty_app_tick(Ghostty.shared.app) } }
        rt.action_cb = { _, target, action in Ghostty.action(target, action) }
        rt.read_clipboard_cb = { user, _, state, mimes, count, _ in
            guard let view = Ghostty.view(user), let surface = view.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
            let wants = (0..<count).contains { i in mimes?[i].map { String(cString: $0).hasPrefix("text/plain") } ?? false }
            guard wants, let s = NSPasteboard.general.string(forType: .string) else { return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
            Ghostty.complete(surface, s, state, confirmed: false)
            return GHOSTTY_CLIPBOARD_READ_STARTED
        }
        rt.confirm_read_clipboard_cb = { user, confirm, state, request in
            guard let view = Ghostty.view(user), let surface = view.surface else { return }
            // Only a paste the person made themselves; programs may not read the clipboard yet.
            guard request == GHOSTTY_CLIPBOARD_REQUEST_PASTE, let s = NSPasteboard.general.string(forType: .string) else {
                return ghostty_surface_deny_clipboard_request(surface, state)
            }
            let ask = NSAlert()
            ask.messageText = "Paste this text?"
            ask.informativeText = "It could run commands:\n\n" + s.prefix(500)
            ask.addButton(withTitle: "Paste")
            ask.addButton(withTitle: "Cancel")
            if ask.runModal() == .alertFirstButtonReturn {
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

    /// As in the person's Ghostty config, see-through if that is.
    private(set) lazy var background: NSColor = {
        let c: ghostty_config_color_s = value("background", ghostty_config_color_s()), opacity: Double = value("background-opacity", 1.0)
        return NSColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: opacity)
    }()

    func value<T>(_ key: String, _ initial: T) -> T {
        var v = initial
        _ = ghostty_config_get(config, &v, key, UInt(key.utf8.count))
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
        if action.tag == GHOSTTY_ACTION_MOUSE_SHAPE {
            (action.action.mouse_shape == GHOSTTY_MOUSE_SHAPE_TEXT ? NSCursor.iBeam : action.action.mouse_shape == GHOSTTY_MOUSE_SHAPE_POINTER ? .pointingHand : .arrow).set()
            return true
        }
        if action.tag == GHOSTTY_ACTION_OPEN_URL {
            let u = action.action.open_url
            let s = String(decoding: UnsafeRawBufferPointer(start: u.url, count: Int(u.len)), as: UTF8.self)
            guard let url = URL(string: s), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return false }
            return NSWorkspace.shared.open(url)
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

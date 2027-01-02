import AppKit
import Carbon.HIToolbox
import GhosttyKit

/// One terminal, drawn by Ghostty, showing one session. The keyboard and
/// input-method handling follows Ghostty's own Mac app (MIT licence).
final class TerminalView: NSView, NSTextInputClient {
    let session: Int
    private(set) var surface: ghostty_surface_t?
    var onClose: () -> Void = {}
    var onFocus: () -> Void = {}
    /// Called once, when there is something to see.
    var onReady: (() -> Void)?
    var onShown: (() -> Void)?
    /// It has a picture.
    var shown = false {
        didSet {
            if shown, !oldValue { onShown?() }
        }
    }
    private var marked = NSMutableAttributedString()
    /// Text the input method produced during the key event being handled.
    private var typed: [String]?
    private var lastEquivalent: TimeInterval?

    init(session: Int, scale: CGFloat, size: NSSize) {
        self.session = session
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        var c = ghostty_surface_config_new()
        c.platform_tag = GHOSTTY_PLATFORM_MACOS
        c.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        c.userdata = Unmanaged.passUnretained(self).toOpaque()
        c.scale_factor = scale
        c.font_size = TerminalView.sizes[session] ?? 0
        // The size in advance, see `settle` in client.rs.
        let words = ["GMUX_ATTACH", String(session), "GMUX_SIZE", "\(Int(size.width * scale))x\(Int(size.height * scale))"].map { strdup($0) }
        defer { words.forEach { free($0) } }
        var env = [ghostty_env_var_s(key: words[0], value: words[1]), ghostty_env_var_s(key: words[2], value: words[3])]
        env.withUnsafeMutableBufferPointer {
            c.env_vars = $0.baseAddress
            c.env_var_count = $0.count
            surface = ghostty_surface_new(Ghostty.shared.app, &c)
        }
        resized()
        // Follows the visible part by itself.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Text that was made bigger or smaller, by session: a terminal that was
    /// not in view for a while is made anew.
    private static var sizes: [Int: Float] = [:]
    var textSize: Float { surface.map { ghostty_surface_inherited_config($0, GHOSTTY_SURFACE_CONTEXT_SPLIT).font_size } ?? 0 }

    /// Ends the connector, not the session.
    func dispose() {
        let now = textSize, usual: Float = Ghostty.shared.value("font-size", 0)
        TerminalView.sizes[session] = now == 0 || now == usual ? nil : now
        if let surface { ghostty_surface_free(surface) }
        surface = nil
    }

    func ready() {
        // The picture is drawn on the next frame.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            self?.shown = true
            self?.onReady?()
            self?.onReady = nil
        }
    }

    var grid: String? {
        guard let surface else { return nil }
        let s = ghostty_surface_size(surface)
        return s.columns > 0 && s.rows > 0 ? "\(s.columns)x\(s.rows)" : nil
    }

    /// One of Ghostty's own actions, as in its `keybind` setting.
    @discardableResult
    func act(_ action: String) -> Bool {
        guard let surface else { return false }
        return action.withCString { ghostty_surface_binding_action(surface, $0, UInt(action.utf8.count)) }
    }

    func setVisible(_ on: Bool) {
        if let surface { ghostty_surface_set_occlusion(surface, on) }
    }

    /// As if pasted.
    func write(_ text: String) {
        if let surface { text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) } }
    }

    // MARK: for VoiceOver

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { controller.session(session).map { "Terminal, \($0.name)" } ?? "Terminal" }
    /// What is on the screen, only made when something asks for it.
    override func accessibilityValue() -> Any? {
        guard !locked, let surface else { return nil }
        let all = ghostty_selection_s(top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
                                      bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0), rectangle: false)
        var t = ghostty_text_s()
        guard ghostty_surface_read_text(surface, all, &t) else { return nil }
        defer { ghostty_surface_free_text(surface, &t) }
        return String(decoding: UnsafeRawBufferPointer(start: t.text, count: Int(t.text_len)), as: UTF8.self)
    }

    // MARK: size and focus

    private func resized() {
        guard let surface else { return }
        let px = convertToBacking(bounds.size)
        if px.width > 0, px.height > 0 { ghostty_surface_set_size(surface, UInt32(px.width), UInt32(px.height)) }
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        resized()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let window, let surface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor)
        resized()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        moved()
    }

    /// To a window, or with it to another display: each has its own pace.
    func moved() {
        if let surface, let id = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 {
            ghostty_surface_set_display_id(surface, id)
        }
        viewDidChangeBackingProperties()
    }

    /// Under the veil of a private tab: no key, and nothing read out.
    var locked = false
    override var acceptsFirstResponder: Bool { !locked }

    override func becomeFirstResponder() -> Bool {
        // Asked directly, AppKit does not look at the above.
        guard !locked else { return false }
        if let surface { ghostty_surface_set_focus(surface, window?.isKeyWindow ?? false) }
        onFocus()
        return true
    }

    override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }

    func windowFocus(_ on: Bool) {
        if let surface { ghostty_surface_set_focus(surface, on && window?.firstResponder === self) }
    }

    // MARK: keyboard

    private static func mods(_ f: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var m = GHOSTTY_MODS_NONE.rawValue
        if f.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if f.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if f.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if f.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        if f.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        // Device bits say which side: `macos-option-as-alt = left` needs it.
        if f.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { m |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if f.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { m |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if f.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { m |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if f.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { m |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(m)
    }

    @discardableResult
    private func key(_ action: ghostty_input_action_e, _ e: NSEvent, translated: NSEvent.ModifierFlags? = nil, text: String? = nil, composing: Bool = false) -> Bool {
        guard let surface else { return false }
        var k = ghostty_input_key_s()
        k.action = action
        k.keycode = UInt32(e.keyCode)
        k.mods = Self.mods(e.modifierFlags)
        k.consumed_mods = Self.mods((translated ?? e.modifierFlags).subtracting([.control, .command]))
        k.composing = composing
        if e.type != .flagsChanged { k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0 }
        // Ghostty encodes control characters itself.
        guard let text, let first = text.utf8.first, first >= 0x20 else { return ghostty_surface_key(surface, k) }
        return text.withCString {
            k.text = $0
            return ghostty_surface_key(surface, k)
        }
    }

    private static func plainText(_ e: NSEvent) -> String? {
        guard let s = e.characters else { return nil }
        if s.count == 1, let u = s.unicodeScalars.first {
            if u.value < 0x20 { return e.characters(byApplyingModifiers: e.modifierFlags.subtracting(.control)) }
            if (0xF700...0xF8FF).contains(u.value) { return nil }   // function keys
        }
        return s
    }

    private static var layout: String? {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(), let p = TISGetInputSourceProperty(src, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    override func keyDown(with e: NSEvent) {
        guard let surface else { return }
        // Settings such as option-as-alt change which modifiers make text.
        let use = ghostty_surface_key_translation_mods(surface, Self.mods(e.modifierFlags)).rawValue
        var flags = e.modifierFlags
        for (flag, bit) in [(NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL), (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER)] {
            if use & bit.rawValue != 0 { flags.insert(flag) } else { flags.remove(flag) }
        }
        // The same event object if nothing changed: Korean input depends on it.
        let te = flags == e.modifierFlags ? e : NSEvent.keyEvent(
            with: e.type, location: e.locationInWindow, modifierFlags: flags, timestamp: e.timestamp, windowNumber: e.windowNumber, context: nil,
            characters: e.characters(byApplyingModifiers: flags) ?? "", charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "",
            isARepeat: e.isARepeat, keyCode: e.keyCode) ?? e
        let action = e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let wasMarked = marked.length > 0
        let layout = wasMarked ? nil : Self.layout
        typed = []
        lastEquivalent = nil
        interpretKeyEvents([te])
        let got = typed ?? []
        typed = nil
        if !wasMarked && layout != Self.layout { return }   // the key switched the keyboard
        preedit(clear: wasMarked)
        let composing = marked.length > 0 || wasMarked
        if got.isEmpty {
            if composing, let c = e.characters?.utf8.first, c < 0x20 { return }   // belongs to the input method
            key(action, e, translated: te.modifierFlags, text: Self.plainText(te), composing: composing)
        } else {
            for t in got { key(action, e, translated: te.modifierFlags, text: t) }
        }
    }

    override func keyUp(with e: NSEvent) { key(GHOSTTY_ACTION_RELEASE, e) }

    override func flagsChanged(with e: NSEvent) {
        let on: [UInt16: NSEvent.ModifierFlags] = [56: .shift, 60: .shift, 59: .control, 62: .control, 58: .option, 61: .option, 55: .command, 54: .command, 57: .capsLock]
        guard let flag = on[e.keyCode], marked.length == 0 else { return }
        key(e.modifierFlags.contains(flag) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, e)
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self, let surface else { return false }
        // The app's own menu first, then Ghostty's shortcuts from the config.
        if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return true }
        var k = ghostty_input_key_s()
        k.action = GHOSTTY_ACTION_PRESS
        k.keycode = UInt32(e.keyCode)
        k.mods = Self.mods(e.modifierFlags)
        k.consumed_mods = Self.mods(e.modifierFlags.subtracting([.control, .command]))
        k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        let bound = (e.characters ?? "").withCString {
            k.text = $0
            return ghostty_surface_key_is_binding(surface, k, nil)
        }
        if bound || (e.modifierFlags.contains(.control) && ["\r", "/"].contains(e.charactersIgnoringModifiers)) {
            keyDown(with: e)
            return true
        }
        guard e.timestamp != 0, !e.modifierFlags.isDisjoint(with: [.command, .control]) else {
            lastEquivalent = nil
            return false
        }
        if lastEquivalent == e.timestamp {
            lastEquivalent = nil
            keyDown(with: e)
            return true
        }
        lastEquivalent = e.timestamp
        return false
    }

    override func doCommand(by selector: Selector) {
        // Nobody wanted this shortcut: send it round again, to the program.
        if let lastEquivalent, let e = NSApp.currentEvent, e.timestamp == lastEquivalent { NSApp.sendEvent(e) }
    }

    // MARK: input methods

    private func preedit(clear: Bool = true) {
        guard let surface else { return }
        if marked.length > 0 {
            let s = marked.string
            s.withCString { ghostty_surface_preedit(surface, $0, numericCast(s.utf8.count)) }
        } else if clear {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        unmarkText()
        if typed != nil {
            typed?.append(s)
        } else if let surface, !s.isEmpty {
            // Dictation, the emoji picker.
            var k = ghostty_input_key_s()
            k.action = GHOSTTY_ACTION_PRESS
            s.withCString {
                k.text = $0
                _ = ghostty_surface_key(surface, k)
            }
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString).map(NSMutableAttributedString.init(attributedString:)) ?? NSMutableAttributedString(string: string as? String ?? "")
        if typed == nil { preedit() }
    }

    func unmarkText() {
        guard marked.length > 0 else { return }
        marked = NSMutableAttributedString()
        preedit()
    }

    func hasMarkedText() -> Bool { marked.length > 0 }
    func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        var (x, y, w, h) = (0.0, 0.0, 0.0, 0.0)
        if let surface { ghostty_surface_ime_point(surface, &x, &y, &w, &h) }
        let r = convert(NSRect(x: x, y: bounds.height - y, width: 0, height: h), to: nil)
        return window?.convertToScreen(r) ?? r
    }

    // MARK: mouse

    private func button(_ e: NSEvent, _ state: ghostty_input_mouse_state_e, _ b: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(surface, state, b, Self.mods(e.modifierFlags))
    }

    private func moved(_ e: NSEvent) {
        guard let surface else { return }
        let p = convert(e.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, Self.mods(e.modifierFlags))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        moved(e)
        button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }
    override func mouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT) }
    override func rightMouseDown(with e: NSEvent) { button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) }
    override func rightMouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) }
    override func otherMouseDown(with e: NSEvent) { button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE) }
    override func otherMouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE) }
    override func mouseMoved(with e: NSEvent) { moved(e) }
    override func mouseDragged(with e: NSEvent) { moved(e) }
    override func mouseExited(with e: NSEvent) {
        if let surface, NSEvent.pressedMouseButtons == 0 { ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(e.modifierFlags)) }
    }

    override func scrollWheel(with e: NSEvent) {
        guard let surface else { return }
        let precise = e.hasPreciseScrollingDeltas
        let phases: [(NSEvent.Phase, Int32)] = [(.began, 1), (.stationary, 2), (.changed, 3), (.ended, 4), (.cancelled, 5), (.mayBegin, 6)]
        let momentum = phases.first { e.momentumPhase == $0.0 }?.1 ?? 0
        let k = precise ? 2.0 : 1.0
        ghostty_surface_mouse_scroll(surface, e.scrollingDeltaX * k, e.scrollingDeltaY * k, (precise ? 1 : 0) | momentum << 1)
    }

    // MARK: edit menu

    private func perform(_ action: String) {
        if let surface { _ = ghostty_surface_binding_action(surface, action, numericCast(action.utf8.count)) }
    }
    @objc func copy(_ sender: Any?) { perform("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { perform("paste_from_clipboard") }
    override func selectAll(_ sender: Any?) { perform("select_all") }
}

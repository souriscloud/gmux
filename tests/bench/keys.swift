// Presses keys as a person does: keys cmd+y, ctrl+opt+t, =some text
import AppKit
import Carbon.HIToolbox
let codes: [String: Int] = ["return": kVK_Return, "esc": kVK_Escape]
let mods: [String: CGEventFlags] = ["cmd": .maskCommand, "ctrl": .maskControl, "opt": .maskAlternate, "shift": .maskShift]
// Where a character is on the keyboard in use.
let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
let data = unsafeBitCast(TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData), to: CFData.self)
let layout = UnsafeRawPointer(CFDataGetBytePtr(data)!).assumingMemoryBound(to: UCKeyboardLayout.self)
func code(_ c: String) -> Int {
    if let k = codes[c] { return k }
    for k in 0..<128 {
        var dead: UInt32 = 0, n = 0, s = [UniChar](repeating: 0, count: 4)
        UCKeyTranslate(layout, UInt16(k), UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), 1, &dead, 4, &n, &s)
        if String(utf16CodeUnits: s, count: n) == c { return k }
    }
    return 49
}
func press(_ k: Int, _ f: CGEventFlags) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(k), keyDown: down)
        e?.flags = f
        e?.post(tap: .cghidEventTap)
        usleep(12000)
    }
}
for a in CommandLine.arguments.dropFirst() {
    if a.hasPrefix("=") { a.dropFirst().forEach { press(code(String($0)), []) }; continue }
    let p = a.split(separator: "+").map(String.init)
    press(code(p.last!), p.dropLast().reduce(into: []) { $0.insert(mods[$1]!) })
}

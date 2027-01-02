// What is seen through a window: glass <window id>. A white window of its own
// lies behind, with stripes for the word "stripes" on stdin, and only these
// two are in the picture, whatever else is on the screen. Each line: the time
// and the commonest brightness in the left and the right half of the
// terminals, how much the brightness changes along a free line, and how many of
// a thousand points are a hole.
import AppKit

typealias Make = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
let make = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray")!, to: Make.self)
let id = UInt32(CommandLine.arguments[1])!

final class Back: NSView {
    var stripes = false { didSet { needsDisplay = true } }
    override func draw(_: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.black.setFill()
        if stripes { for x in stride(from: 0, to: bounds.width, by: 16) { NSRect(x: x, y: 0, width: 8, height: bounds.height).fill() } }
    }
}

func frame() -> CGRect? {
    guard let a = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]], let b = a.first?["kCGWindowBounds"] else { return nil }
    return CGRect(dictionaryRepresentation: b as! CFDictionary)
}

NSApplication.shared.setActivationPolicy(.accessory)
guard let r = frame() else { print("no window"); exit(1) }
let back = Back(), w = NSWindow(contentRect: NSRect(x: r.minX, y: NSScreen.screens[0].frame.height - r.maxY, width: r.width, height: r.height), styleMask: .borderless, backing: .buffered, defer: false)
w.contentView = back
w.ignoresMouseEvents = true
w.level = NSWindow.Level(-1)
w.orderBack(nil)
Thread.detachNewThread {
    while let l = readLine() { DispatchQueue.main.async { back.stripes = l == "stripes" } }
    exit(0)
}
var ids: [UnsafeRawPointer?] = [UnsafeRawPointer(bitPattern: UInt(id)), UnsafeRawPointer(bitPattern: UInt(w.windowNumber))]
let both = CFArrayCreate(nil, &ids, 2, nil)!
while true {
    RunLoop.main.run(until: Date() + 0.004)
    autoreleasepool {
        let now = frame()
        guard let im = make(r, both, 1 | 1 << 4)?.takeRetainedValue() else { return }        // one pixel per point
        let (W, H) = (im.width, im.height), at = Date().timeIntervalSince1970
        var px = [UInt8](repeating: 0, count: W * H)
        CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(im, in: CGRect(x: 0, y: 0, width: W, height: H))
        func common(_ from: Int, _ to: Int) -> Int {
            var h = [Int](repeating: 0, count: 256)
            for y in stride(from: H / 3, to: H * 9 / 10, by: 5) { for x in stride(from: from, to: to, by: 3) { h[Int(px[y * W + x])] += 1 } }
            return h.firstIndex(of: h.max()!)!
        }
        let line = px[(H * 8 / 10 * W + W * 8 / 10)..<(H * 8 / 10 * W + W * 9 / 10)]
        // To the edges of the window as it is now, without its round corners.
        guard let now, now == frame() else { return }
        let (x0, x1, y1) = (Int(now.minX - r.minX) + W * 3 / 10, Int(now.maxX - r.minX) - 14, Int(now.maxY - r.minY) - 14)
        var (holes, all) = (0, 0)
        for y in stride(from: H / 3, to: min(y1, H), by: 3) { for x in stride(from: x0, to: min(x1, W), by: 3) { all += 1; if px[y * W + x] > 150 { holes += 1 } } }
        print(at, common(W * 3 / 10, W * 55 / 100), common(W * 7 / 10, W * 95 / 100), Int(line.max()!) - Int(line.min()!), holes * 1000 / all)
        fflush(stdout)
    }
}

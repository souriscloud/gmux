// Prints when the first real window of a program from <folder> is on the
// screen (seconds since 1970) and its size; waits up to 30 seconds.
import AppKit
let folder = CommandLine.arguments[1], end = Date() + 30
func path(_ p: Int32) -> String { var b = [CChar](repeating: 0, count: 4096); proc_pidpath(p, &b, 4096); return String(cString: b) }
while Date() < end {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in all where w[kCGWindowLayer as String] as? Int == 0 {
        guard let p = w[kCGWindowOwnerPID as String] as? Int32, path(p).hasPrefix(folder), w[kCGWindowAlpha as String] as? Double ?? 0 > 0.5,
              let b = w[kCGWindowBounds as String] as? [String: Double], b["Width"]! > 200, b["Height"]! > 150 else { continue }
        print(Date().timeIntervalSince1970, Int(b["Width"]!), Int(b["Height"]!)); exit(0)
    }
    usleep(4000)
}
exit(1)

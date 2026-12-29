import AppKit

/// Notices when the window did not react: how long the main thread was at work
/// between two waits. Two looks at the clock each time, and no timer, so it
/// costs nothing while nothing happens. The service writes it down, see `health.rs`.
enum Standstill {
    /// From here on a person can feel it.
    private static let most = 0.25
    private static var since = 0.0
    private static var observer: CFRunLoopObserver?

    static func watch() {
        // Starting takes its time, and is not what this is about.
        since = 0
        let when = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        // Last of all, since AppKit draws just before it waits.
        observer = CFRunLoopObserverCreateWithHandler(nil, when, true, .max) { _, now in
            // Does not run on while the Mac sleeps.
            let t = CACurrentMediaTime()
            if now == .afterWaiting { return since = t }
            let took = t - since
            if since > 0, took > most { Service.ask(["do": "stalled", "ms": Int(took * 1000)]) { _ in } }
            since = 0
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
}

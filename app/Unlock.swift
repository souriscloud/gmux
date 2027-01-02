import AppKit

/// 1Password asks for a finger and names gmux, not which of its sessions. This
/// says it, next to that window: who, what for, and what it wants to read. It
/// takes no clicks and no keys, and goes when the window does.
final class Unlock {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 84), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let badge = NSImageView(), who = NSTextField(labelWithString: ""), why = NSTextField(labelWithString: ""), what = NSTextField(labelWithString: ""), light = About.Light()
    private var asks: [Session] = [], timer: Timer?, looking = false
    var words: String { [who, why, what].filter { !$0.isHidden }.map(\.stringValue).joined(separator: "|") }
    var number: Int { panel.windowNumber }
    var isVisible: Bool { panel.isVisible }
    /// For the self-test: as if its window were there.
    var posed: NSRect?

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        who.font = Help.rounded(15, .bold)
        who.textColor = .white
        why.font = .systemFont(ofSize: 12.5)
        why.textColor = Glass.soft
        what.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        what.textColor = Glass.soft
        for t in [who, why] { t.lineBreakMode = .byTruncatingTail }
        what.lineBreakMode = .byTruncatingMiddle
        for t in [who, why, what] { t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let all = NSStackView(views: [who, why, what]), body = NSView()
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 3
        for v in [badge, all] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 16), badge.centerYAnchor.constraint(equalTo: body.centerYAnchor), badge.widthAnchor.constraint(equalToConstant: 34), badge.heightAnchor.constraint(equalToConstant: 34),
            all.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 12), all.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor, constant: -16), all.centerYAnchor.constraint(equalTo: body.centerYAnchor),
        ])
        panel.contentView = Glass.view(body, NSSize(width: 440, height: 84), radius: 22, light: light)
    }

    func update(_ all: [Session], _ tint: NSColor) {
        let new = all.filter { !($0.unlock ?? "").isEmpty }
        guard new != asks else { return }
        asks = new
        light.tone(tint)
        guard let s = asks.first else {
            timer?.invalidate()
            timer = nil
            return panel.orderOut(nil)
        }
        badge.image = s.kind.badge(34)
        who.stringValue = asks.count == 1 ? "“\(s.name)” asks 1Password" : "These ask 1Password: " + asks.map(\.name).joined(separator: ", ")
        // With several nobody knows whose turn it is.
        why.stringValue = asks.count == 1 ? [s.purpose ?? "", s.title == s.name ? "" : s.title].first { !$0.isEmpty } ?? "" : ""
        what.stringValue = asks.count == 1 && s.unlock != Session.secretly ? s.unlock ?? "" : ""
        for t in [why, what] { t.isHidden = t.stringValue.isEmpty }
        if timer == nil { timer = .scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.look() } }
        look()
    }

    private func look() {
        if let posed { return show(posed) }
        guard !looking else { return }
        looking = true
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.1password.1password").map(\.processIdentifier)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let r = pids.isEmpty ? nil : Unlock.window(of: pids)
            DispatchQueue.main.async {
                guard let self else { return }
                self.looking = false
                if let r, !self.asks.isEmpty { self.show(r) } else { self.panel.orderOut(nil) }
            }
        }
    }

    /// Its question floats above everything; its main window does not. Seen: 400x325 and 550x221, in layer 101.
    private static func window(of pids: [pid_t]) -> NSRect? {
        for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard let p = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(p), let l = w[kCGWindowLayer as String] as? Int, l > 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width >= 300, r.width <= 700, r.height >= 150, r.height <= 450 else { continue }
            return r
        }
        return nil
    }

    private func show(_ r: NSRect) {
        // Counted from the top there, from the bottom here.
        let top = NSScreen.screens.first?.frame.maxY ?? 0, it = NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        let area = (NSScreen.screens.first { $0.frame.intersects(it) } ?? NSScreen.main)?.visibleFrame ?? .zero, size = panel.frame.size
        let below = it.minY - 10 - size.height, y = below >= area.minY ? below : min(it.maxY + 10, area.maxY - size.height)
        let at = NSPoint(x: min(max(it.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8), y: y)
        if panel.frame.origin != at { panel.setFrameOrigin(at) }
        guard !panel.isVisible else { return }
        panel.level = .screenSaver
        if Controller.test == nil { panel.orderFrontRegardless() } else { panel.level = .normal; panel.orderBack(nil) }
        NSAccessibility.post(element: panel, notification: .announcementRequested, userInfo: [.announcement: words.replacingOccurrences(of: "|", with: ", "), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

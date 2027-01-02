import AppKit

/// What the service sends after every change.
struct World: Decodable {
    var sessions: [Session] = []
    var layout = Layout()
    var problems: [String]?
}

struct Layout: Decodable, Equatable {
    var spaces: [Space] = []
    var options: [String: Bool] = [:]
    /// Lines kept above a terminal, if that was changed.
    var history: Int?
    var lines: Int { history ?? 50_000 }

    init(spaces: [Space] = []) { self.spaces = spaces }
    /// Without the one for quick terminals, which comes last.
    var shown: [Space] { spaces.filter { !$0.isQuick } }
    func on(_ option: String) -> Bool { options[option] ?? !["carry_on", "after_limit", "agents_answer", "agents_end"].contains(option) }
    /// Whether its tab, group or space is muted: "", "done" or "all".
    func mute(_ session: Int) -> String {
        guard let t = tab(with: session) else { return "" }
        let all = [t.mute, group(of: t.id)?.mute ?? "", space(of: t.id)?.mute ?? ""]
        return all.contains("all") ? "all" : all.contains("done") ? "done" : ""
    }

    func space(_ id: Int?) -> Space? { spaces.first { $0.id == id } }
    func item(_ id: Int?) -> Item? { spaces.lazy.compactMap { $0.item(id) }.first }
    func space(of item: Int?) -> Space? { spaces.first { $0.item(item) != nil } }
    func tab(with session: Int?) -> Item? { spaces.lazy.flatMap(\.tabs).first { $0.sessions.contains(session ?? -1) } }
    func group(of tab: Int?) -> Item? { spaces.lazy.flatMap(\.items).first { $0.group && $0.tabs.contains { $0.id == tab } } }
}

struct Space: Decodable, Equatable {
    let id: Int
    var name, icon, color, folder: String
    var env: [String: String]
    var mute: String
    /// Missing from services that do not know it.
    var quick: Bool?
    var items: [Item]
    var isQuick: Bool { quick ?? false }

    /// Top to bottom, those in groups too.
    var tabs: [Item] { items.flatMap { $0.group ? $0.tabs : [$0] } }
    var sessions: [Int] { items.flatMap(\.sessions) }
    func item(_ id: Int?) -> Item? { items.first { $0.id == id } ?? tabs.first { $0.id == id } }
}

/// A tab (has a `root`) or a group (has `tabs`).
struct Item: Decodable, Equatable {
    let id: Int
    var group: Bool
    var name, color, mute: String
    var collapsed: Bool
    /// Missing from services that do not know it.
    var `private`: Bool?
    var tabs: [Item]
    var root: Node?

    var sessions: [Int] { (root?.sessions ?? []) + tabs.flatMap(\.sessions) }
    var isSplit: Bool { root.map { !$0.parts.isEmpty } ?? false }
}

struct Node: Decodable, Equatable {
    let id: Int
    var session: Int?
    var down: Bool
    var ratio: Double
    var parts: [Node]

    var sessions: [Int] { (session.map { [$0] } ?? []) + parts.flatMap(\.sessions) }

    func rects(_ r: NSRect, gap: CGFloat, _ leaf: (Int, NSRect) -> Void, _ line: (Node, NSRect, NSRect) -> Void = { _, _, _ in }) {
        if let session { return leaf(session, r) }
        guard parts.count == 2 else { return }
        var (a, b, l) = (r, r, r)
        if down {
            a.size.height = ((r.height - gap) * ratio).rounded()
            l.origin.y = a.maxY; l.size.height = gap
            b.origin.y = l.maxY; b.size.height = r.maxY - l.maxY
        } else {
            a.size.width = ((r.width - gap) * ratio).rounded()
            l.origin.x = a.maxX; l.size.width = gap
            b.origin.x = l.maxX; b.size.width = r.maxX - l.maxX
        }
        line(self, l, r)
        parts[0].rects(a, gap: gap, leaf, line)
        parts[1].rects(b, gap: gap, leaf, line)
    }

    /// The splits around a session, the closest last, and whether it is in the first part.
    func around(_ s: Int) -> [(Node, Bool)] {
        for (i, p) in parts.enumerated() where p.sessions.contains(s) { return [(self, i == 0)] + p.around(s) }
        return []
    }

    mutating func set(_ split: Int, ratio r: Double) {
        if id == split, !parts.isEmpty { ratio = r }
        for i in parts.indices { parts[i].set(split, ratio: r) }
    }
}

enum Agent: String, CaseIterable {
    case claude, codex, cursor, agy, shell

    var title: String { ["Claude", "Codex", "Cursor", "Antigravity", "Shell"][Agent.allCases.firstIndex(of: self)!] }
    private var symbol: String { ["asterisk", "chevron.left.forwardslash.chevron.right", "cursorarrow", "arrow.up.forward", "terminal"][Agent.allCases.firstIndex(of: self)!] }
    private var color: NSColor {
        switch self {
        case .claude: NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case .codex: NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1)
        case .cursor: NSColor(white: 0.12, alpha: 1)
        case .agy: NSColor(srgbRed: 0.26, green: 0.52, blue: 0.96, alpha: 1)
        case .shell: NSColor(white: 0.42, alpha: 1)
        }
    }

    private static var made: [String: NSImage] = [:]

    /// A small tile, so the kind shows at a glance.
    func badge(_ size: CGFloat) -> NSImage {
        let key = "\(rawValue)\(size)"
        if let i = Agent.made[key] { return i }
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: title)!
            .withSymbolConfiguration(.init(pointSize: size * 0.5, weight: .bold).applying(.init(paletteColors: [.white])))!
        let i = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            self.color.setFill()
            NSBezierPath(roundedRect: r, xRadius: size * 0.27, yRadius: size * 0.27).fill()
            let g = glyph.size
            glyph.draw(in: NSRect(x: (r.width - g.width) / 2, y: (r.height - g.height) / 2, width: g.width, height: g.height))
            return true
        }
        i.accessibilityDescription = title
        Agent.made[key] = i
        return i
    }
}

extension Session {
    var kind: Agent { Agent(rawValue: agent ?? "") ?? .shell }
    /// "Claude", "vim", "Shell".
    var label: String { kind != .shell || (running ?? "").isEmpty ? kind.title : running! }
    var busy: Bool { kind != .shell || !(running ?? "").isEmpty }
    var folder: String { (cwd as NSString).abbreviatingWithTildeInPath }
    /// `main ±3`
    var git: String { (branch ?? "").isEmpty ? "" : branch! + ((changes ?? 0) > 0 ? " ±\(changes!)" : "") }
    /// It stopped with a question in its own words.
    var wonders: Bool { doing == .done && asks ?? false && !(marked ?? false) }
    /// Its last words can be read and answered on a card.
    var talks: Bool { [.done, .idle].contains(doing) && [.claude, .codex].contains(kind) }
    var isLimited: Bool { (limited ?? 0) > 0 && !doing.blocked && doing != .working }
    /// It has stopped, but it is not finished.
    var color: NSColor { isLimited ? .systemOrange : doing.color }
    private var limit: String {
        guard let t = limited, t > 1 else { return "stopped at its usage limit" }
        let d = Date(timeIntervalSince1970: Double(t))
        if d < Date() { return "its usage limit has reset" }
        return "usage limit until " + (Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .shortened) : d.formatted(.dateTime.weekday().hour().minute()))
    }
    /// Instead of what it asks for, in a private tab.
    static let secretly = "private"
    /// Like `doing.words`, but it knows more.
    var words: String { isLimited ? limit : marked ?? false && doing == .done ? "to come back to" : wonders ? "asks you something" : doing.words }
    /// For how long, if that is worth a word: `12 min`.
    var ago: String {
        guard doing.needs || doing == .working, let since, since > 0 else { return "" }
        let m = (Int(Date().timeIntervalSince1970) - since) / 60
        return m < 1 ? "" : m < 60 ? "\(m) min" : m < 60 * 24 ? "\(m / 60) h" : "\(m / 1440) d"
    }
    static let interrupted = "Interrupted by a restart"
    var detail: String {
        let m = message ?? ""
        let now = words.prefix(1).uppercased() + words.dropFirst() + (ago.isEmpty ? "" : " · " + ago)
        if hidden ?? false { return doing.needs ? now + " · Private" : "Private" }
        if isLimited { return now }
        if doing.needs { return now + (m.isEmpty ? "" : " · " + m) }
        return label + " · " + (doing == .working && !m.isEmpty ? m : title.isEmpty || title == name ? folder : title)
    }
}

enum Tint {
    static let names = ["blue", "indigo", "purple", "pink", "red", "orange", "yellow", "green", "mint", "teal", "brown", "gray"]

    /// A name from the list or `#rrggbb`.
    static func color(_ s: String) -> NSColor? {
        let all: [NSColor] = [.systemBlue, .systemIndigo, .systemPurple, .systemPink, .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemMint, .systemTeal, .systemBrown, .systemGray]
        if let i = names.firstIndex(of: s) { return all[i] }
        let hex = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard hex.count == 6, let v = Int(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    static func swatch(_ c: NSColor?) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            let p = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
            if let c { c.setFill(); p.fill() } else { NSColor.tertiaryLabelColor.setStroke(); p.stroke() }
            return true
        }
    }
}

/// The icon of a space: a symbol's name, an emoji, or `file:` and a picture in `folder`.
enum Icon {
    static let folder = (Service.socketPath as NSString).deletingLastPathComponent + "/icons"

    static func image(_ s: String, _ size: CGFloat, _ color: NSColor) -> NSImage {
        if s.hasPrefix("file:"), let i = NSImage(contentsOfFile: folder + "/" + (s.dropFirst(5) as NSString).lastPathComponent) {
            return NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
                NSBezierPath(roundedRect: r, xRadius: size * 0.25, yRadius: size * 0.25).addClip()
                let k = max(r.width / i.size.width, r.height / i.size.height), w = i.size.width * k, h = i.size.height * k
                i.draw(in: NSRect(x: (r.width - w) / 2, y: (r.height - h) / 2, width: w, height: h))
                return true
            }
        }
        if let i = NSImage(systemSymbolName: s, accessibilityDescription: nil) ?? (s.allSatisfy(\.isASCII) ? NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) : nil) {
            return i.withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .semibold).applying(.init(paletteColors: [color]))) ?? i
        }
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let t = NSAttributedString(string: String(s.prefix(2)), attributes: [.font: NSFont.systemFont(ofSize: size * 0.85)]), z = t.size()
            t.draw(at: NSPoint(x: (r.width - z.width) / 2, y: (r.height - z.height) / 2))
            return true
        }
    }

    static let common: [(String, String)] = [
        ("house.fill", "Home"), ("briefcase.fill", "Work"), ("building.2.fill", "Company"), ("person.fill", "Personal"), ("person.2.fill", "Team"), ("hammer.fill", "Build"),
        ("wrench.and.screwdriver.fill", "Tools"), ("flask.fill", "Lab"), ("testtube.2", "Test"), ("ladybug.fill", "Bugs"), ("bolt.fill", "Fast"), ("flame.fill", "Hot"),
        ("sparkles", "AI"), ("brain.fill", "Brain"), ("cpu.fill", "Chip"), ("server.rack", "Server"), ("cloud.fill", "Cloud"), ("externaldrive.fill", "Data"),
        ("globe", "Web"), ("network", "Network"), ("lock.fill", "Security"), ("key.fill", "Keys"), ("terminal.fill", "Terminal"), ("curlybraces", "Code"),
        ("shippingbox.fill", "Package"), ("cart.fill", "Shop"), ("creditcard.fill", "Payments"), ("chart.bar.fill", "Charts"), ("doc.text.fill", "Documents"), ("book.fill", "Book"),
        ("graduationcap.fill", "Learning"), ("paintbrush.fill", "Design"), ("photo.fill", "Pictures"), ("film.fill", "Video"), ("music.note", "Music"), ("mic.fill", "Voice"),
        ("gamecontroller.fill", "Games"), ("visionpro.fill", "Headset"), ("iphone", "Phone"), ("laptopcomputer", "Laptop"), ("car.fill", "Car"), ("airplane", "Travel"),
        ("cup.and.saucer.fill", "Coffee"), ("leaf.fill", "Nature"), ("pawprint.fill", "Animals"), ("heart.fill", "Heart"), ("star.fill", "Star"), ("flag.fill", "Flag"),
        ("moon.fill", "Night"), ("sun.max.fill", "Day"), ("tray.full.fill", "Inbox"), ("archivebox.fill", "Archive"), ("trash.fill", "Scratch"), ("circle.fill", "Dot"),
    ]
}

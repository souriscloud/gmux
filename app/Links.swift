import AppKit
import UniformTypeIdentifiers

/// What a click on a path or link in a terminal opens. Never a program: text
/// goes to the editor, pictures to their app, everything else is only shown.
enum Links {
    struct Spot: Equatable {
        var path: String
        var line: Int?
        var column: Int?
    }

    /// For the self-test, which opens nothing.
    static var last = ""

    static func open(_ text: String, in cwd: String, _ tint: NSColor) {
        let low = text.lowercased()
        if !low.hasPrefix("file:"), low.contains("://") || ["mailto:", "tel:", "magnet:", "news:"].contains(where: low.hasPrefix) {
            last = text
            if Controller.test == nil, let u = URL(string: text) { NSWorkspace.shared.open(u) }
            return
        }
        // A folder can be on a server that does not answer.
        DispatchQueue.global(qos: .userInitiated).async {
            let s = find(text, in: cwd), what = s.map { kind($0.path) }
            DispatchQueue.main.async {
                guard let s, let what else {
                    last = "nothing"
                    return controller.card.note.show("That file is not there", (clean(text).path as NSString).lastPathComponent, tint)
                }
                last = "\(what) \(s.path)" + (s.line.map { ":\($0)" } ?? "")
                if Controller.test != nil { return }
                let u = URL(fileURLWithPath: s.path)
                switch what {
                case .text: edit(s)
                case .media, .folder: NSWorkspace.shared.open(u)
                case .other: NSWorkspace.shared.activateFileViewerSelecting([u])
                }
            }
        }
    }

    enum Kind { case text, media, folder, other }

    private static func kind(_ path: String) -> Kind {
        let u = URL(fileURLWithPath: path).resolvingSymlinksInPath(), v = try? u.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey])
        if v?.isDirectory ?? false { return v?.isPackage ?? true ? .other : .folder }
        // Reading a pipe or a device may never end.
        guard v?.isRegularFile ?? false, let f = try? FileHandle(forReadingFrom: u) else { return .other }
        defer { try? f.close() }
        if let t = UTType(filenameExtension: u.pathExtension), [.image, .pdf, .audiovisualContent].contains(where: t.conforms) { return .media }
        return ((try? f.read(upToCount: 8192)) ?? nil)?.contains(0) ?? false ? .other : .text
    }

    /// Without what only says where in the file.
    static func clean(_ t: String) -> Spot {
        let r = try! NSRegularExpression(pattern: #"^(.+?)(?::(\d+)(?:[:.](\d+))?(?:-\d+)?|\((\d+)(?:, ?(\d+))?\)|#L(\d+)(?:-L?\d+)?):?$"#)
        guard let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return Spot(path: t) }
        func part(_ i: Int) -> String? { Range(m.range(at: i), in: t).map { String(t[$0]) } }
        return Spot(path: part(1) ?? t, line: (part(2) ?? part(4) ?? part(6)).flatMap { Int($0) }, column: (part(3) ?? part(5)).flatMap { Int($0) })
    }

    /// Agents write paths as seen from their folder or from the top of the
    /// repository, git with `a/` and `b/` before them.
    static func find(_ text: String, in cwd: String) -> Spot? {
        let files = FileManager.default
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.lowercased().hasPrefix("file:") {
            t = String(t.dropFirst(5))
            if t.hasPrefix("//") { t = String(t.dropFirst(2).drop { $0 != "/" }) }
            t = t.removingPercentEncoding ?? t
        }
        var tops = [cwd], up = cwd
        while tops.count < 24, !files.fileExists(atPath: up + "/.git"), up != "/", up != NSHomeDirectory(), !up.isEmpty {
            up = (up as NSString).deletingLastPathComponent
            tops.append(up)
        }
        // Without a repository around it only the folder itself counts.
        if !files.fileExists(atPath: up + "/.git") { tops = [cwd] }
        func there(_ p: String) -> String? {
            if p.isEmpty { return nil }
            if p.hasPrefix("/") || p.hasPrefix("~") {
                let full = (p as NSString).expandingTildeInPath
                return files.fileExists(atPath: full) ? full : nil
            }
            for p in [p] + (p.hasPrefix("a/") || p.hasPrefix("b/") ? [String(p.dropFirst(2))] : []) {
                for d in tops { let full = ((d + "/" + p) as NSString).standardizingPath; if files.fileExists(atPath: full) { return full } }
            }
            return nil
        }
        while !t.isEmpty {
            if let p = there(t) { return Spot(path: p) }
            for x in [t, t.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:'\"`)]}>"))] {
                let s = clean(x)
                if let p = there(s.path) { return Spot(path: p, line: s.line, column: s.column) }
            }
            // A path with spaces may have words after it.
            guard let i = t.lastIndex(of: " ") else { return nil }
            t = String(t[..<i])
        }
        return nil
    }

    // MARK: the editor

    private static let known = ["dev.zed.Zed", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.sublimetext.4", "com.panic.Nova", "com.barebones.bbedit", "com.macromates.TextMate"]

    static func name(_ u: URL) -> String { (FileManager.default.displayName(atPath: u.path) as NSString).deletingPathExtension }

    /// The one chosen, or the Mac's own for text, or one for code before TextEdit.
    static var editor: URL? {
        let w = NSWorkspace.shared
        if let id = Controller.defaults.string(forKey: "editor"), let u = w.urlForApplication(withBundleIdentifier: id) { return u }
        let own = w.urlForApplication(toOpen: .plainText)
        if let own, Bundle(url: own)?.bundleIdentifier != "com.apple.TextEdit" { return own }
        return known.lazy.compactMap { w.urlForApplication(withBundleIdentifier: $0) }.first ?? own
    }

    /// Terminals would run a script instead of showing it.
    static var editors: [URL] {
        var seen = Set<String>()
        let runs = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "cloud.souris.gmux"]
        return (known.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } + NSWorkspace.shared.urlsForApplications(toOpen: .plainText)).filter {
            guard let id = Bundle(url: $0)?.bundleIdentifier, !runs.contains(id) else { return false }
            return seen.insert(id).inserted
        }
    }

    private static func edit(_ s: Spot) {
        guard let app = editor else { return NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)]) }
        let id = Bundle(url: app)?.bundleIdentifier ?? "", at = ":\(s.line ?? 1)" + (s.column.map { ":\($0)" } ?? "")
        let path = s.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s.path
        let file = "file://" + path
        var to = URL(fileURLWithPath: s.path)
        if let n = s.line {
            func run(_ tool: String, _ args: [String]) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                try? p.run()
            }
            let link: String? = switch id {
            case let x where x.hasPrefix("dev.zed.Zed"): "zed://file\(path)\(at)"
            case "com.microsoft.VSCode": "vscode://file\(path)\(at)"
            case "com.todesktop.230313mzl4w4u92": "cursor://file\(path)\(at)"
            case "com.exafunction.windsurf": "windsurf://file\(path)\(at)"
            case "com.barebones.bbedit": "x-bbedit://open?url=\(file)&line=\(n)"
            case "com.macromates.TextMate": "txmt://open?url=\(file)&line=\(n)"
            case "com.panic.Nova": "nova://open?path=\(path)&line=\(n)"
            default: nil
            }
            if id == "com.sublimetext.4" { return run(app.path + "/Contents/SharedSupport/bin/subl", [s.path + at]) }
            if id == "com.apple.dt.Xcode" { return run("/usr/bin/xed", ["-l", String(n), s.path]) }
            if let u = link.flatMap(URL.init) { to = u }
        }
        NSWorkspace.shared.open([to], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

import Foundation

/// Folder search in the manner of fzf: every word has to match somewhere,
/// and a match in the folder's own name beats one in the path above it.
struct Folder {
    let path: String
    let name: String
    let shown: String           // with ~ for home
    fileprivate let nameKey: [Character], pathKey: [Character]

    init(_ path: String) {
        self.path = path
        name = (path as NSString).lastPathComponent
        shown = (path as NSString).abbreviatingWithTildeInPath
        nameKey = Folder.key(name)
        pathKey = Folder.key(shown)
    }

    static func key(_ s: String) -> [Character] { Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)) }

    func score(_ words: [[Character]]) -> Int? {
        Folder.score(words, nameKey, pathKey)
    }

    static func score(_ words: [[Character]], _ name: [Character], _ rest: [Character]) -> Int? {
        var total = 0
        for w in words {
            if let s = match(w, name) { total += s + 1000 } else if let s = match(w, rest) { total += s } else { return nil }
        }
        return total - min(rest.count, 200) / 4
    }

    /// Whole at the start, whole at a word's start, whole anywhere, then
    /// letters in order with as few gaps as possible.
    private static func match(_ w: [Character], _ s: [Character]) -> Int? {
        guard !w.isEmpty else { return 0 }
        guard w.count <= s.count else { return nil }
        var best: Int?
        for i in 0...(s.count - w.count) where s[i] == w[0] && s[i..<(i + w.count)].elementsEqual(w) {
            let v = i == 0 ? (w.count == s.count ? 700 : 600) : starts(s, i) ? 500 : 400
            best = max(best ?? 0, v)
        }
        if best != nil { return best }
        for first in s.indices where s[first] == w[0] {
            var at = first, value = 200 + (starts(s, first) ? 40 : 0), ok = true
            for c in w.dropFirst() {
                guard let next = s[(at + 1)...].firstIndex(of: c) else { ok = false; break }
                value += starts(s, next) ? 20 : next == at + 1 ? 10 : -min(next - at, 15)
                at = next
            }
            if ok { best = max(best ?? Int.min, value) }
        }
        return best
    }

    private static func starts(_ s: [Character], _ i: Int) -> Bool { i == 0 || "/-_. ".contains(s[i - 1]) }

    static func words(_ query: String) -> [[Character]] { query.split(separator: " ").map { key(String($0)) } }

    /// `all` comes most useful first; that order decides between equals.
    static func search(_ query: String, in all: [Folder]) -> [Folder] {
        let words = words(query)
        guard !words.isEmpty else { return all }
        return all.enumerated().compactMap { i, f in f.score(words).map { (f, $0, i) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map(\.0)
    }

    /// For a typed path (`~/wo`, `/etc/`): the folders it could become.
    static func complete(_ typed: String) -> [Folder] {
        let full = (typed as NSString).expandingTildeInPath
        let open = typed.hasSuffix("/") || typed == "~"
        let dir = open ? full : (full as NSString).deletingLastPathComponent
        let part = open ? "" : (full as NSString).lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        let hits = names.filter { ($0.hasPrefix(".") == part.hasPrefix(".")) && (part.isEmpty || key($0).starts(with: key(part))) }
            .map { (dir as NSString).appendingPathComponent($0) }
            .filter { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && d.boolValue }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(Folder.init)
        return (open && !dir.isEmpty ? [Folder(dir)] : []) + hits
    }
}

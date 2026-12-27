import AppKit
import Security

/// Keeps the app current from the releases on GitHub. Whatever arrives has to
/// be signed by the same developer and be newer, or it is thrown away.
final class Updater {
    struct Problem: LocalizedError { let errorDescription: String? }
    private struct Release: Decodable {
        struct Asset: Decodable { let name: String, url: URL }
        let tag_name: String
        let assets: [Asset]
    }

    private static let environment = ProcessInfo.processInfo.environment
    private static let feed = environment["GMUX_FEED"].flatMap(URL.init) ?? URL(string: "https://api.github.com/repos/souriscloud/gmux/releases/latest")!
    private static let signer = """
        anchor apple generic and identifier "cloud.souris.gmux" and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "26GLU32796"
        """
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    /// Started again after an update while the window was closed.
    static let background = CommandLine.arguments.contains("--background")

    /// Where the app goes that was replaced. macOS checks a running program
    /// against its file, and refuses it everything once that is gone; so it
    /// stays for as long as a service from it runs.
    static let kept = URL(fileURLWithPath: (Service.socketPath as NSString).deletingLastPathComponent + "/replaced")

    /// A checked copy, waiting to take the place of this one.
    private(set) var ready: (version: String, app: URL)?
    var onReady: () -> Void = {}
    var wanted: () -> Bool = { true }
    private let work = DispatchQueue(label: "gmux.update", qos: .utility)
    private var timer: Timer?

    /// Builds made for trying things out are signed by nobody and stay as they are.
    private static let released = (try? check(Bundle.main.bundleURL)) != nil

    func start() {
        guard Controller.test == nil || Controller.test == "update" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Controller.test == nil ? 10 : 1)) { [weak self] in self?.quietly() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.quietly() }
        timer?.tolerance = 1800
    }

    private func quietly() { if wanted() { look { r in if case .failure(let e) = r { NSLog("gmux update: %@", e.localizedDescription) } } } }

    /// Answers with the version that is ready, or nil if this one is the newest.
    func look(_ done: @escaping (Result<String?, Error>) -> Void) {
        work.async { [self] in
            let r = Result { try fetch() }
            DispatchQueue.main.async {
                if case .success(let new?) = r {
                    self.ready = new
                }
                // Also one that still waits from an earlier time.
                if self.ready != nil { self.onReady() }
                done(r.map { _ in self.ready?.version })
            }
        }
    }

    private func fetch() throws -> (version: String, app: URL)? {
        guard Updater.released else { throw Problem(errorDescription: "This copy was built here and does not update itself.") }
        let token = Updater.token()
        let r: Release
        do { r = try JSONDecoder().decode(Release.self, from: Updater.get(Updater.feed, token, "application/vnd.github+json")) } catch is DecodingError { throw Problem(errorDescription: "The answer from GitHub could not be read.") }
        let new = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
        guard Updater.newer(new, than: DispatchQueue.main.sync { ready?.version } ?? Updater.version) else { return nil }
        guard let a = r.assets.first(where: { $0.name == "gmux.zip" }) else { throw Problem(errorDescription: "Release \(new) has no app in it yet.") }
        let me = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: me.deletingLastPathComponent().path) else {
            throw Problem(errorDescription: "gmux \(new) is out, but this copy cannot be replaced where it is. Move gmux to the Applications folder.")
        }
        // On the same disk, so that it can take this one's place in one step.
        let dir = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: me, create: true)
        do {
            let zip = dir.appendingPathComponent("gmux.zip"), app = dir.appendingPathComponent("gmux.app")
            try Updater.get(a.url, token, "application/octet-stream").write(to: zip)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, dir.path]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw Problem(errorDescription: "The download is damaged.") }
            try FileManager.default.removeItem(at: zip)
            try Updater.check(app)
            // What it says itself counts, not what the release is called.
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as? [String: Any]
            guard let v = plist?["CFBundleShortVersionString"] as? String, v == new else { throw Problem(errorDescription: "The download is not version \(new).") }
            return (v, app)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    static func newer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    private static func check(_ app: URL) throws {
        var code: SecStaticCode?, rule: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(signer as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
        else { throw Problem(errorDescription: "The download is not signed by the maker of gmux, so it was not used.") }
    }

    /// The releases are private for now: GitHub's own tool knows who may see them.
    private static func token() -> String? {
        guard let gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first(where: FileManager.default.isExecutableFile) else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: gh)
        p.arguments = ["auth", "token", "--hostname", "github.com", "--user", "souriscloud"]
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let t = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return p.terminationStatus == 0 && !t.isEmpty ? t : nil
    }

    private final class Redirect: NSObject, URLSessionTaskDelegate {
        /// GitHub sends downloads on to another server, which must not get the token.
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest r: URLRequest, completionHandler go: @escaping (URLRequest?) -> Void) {
            var r = r
            if r.url?.host != "api.github.com" { r.setValue(nil, forHTTPHeaderField: "Authorization") }
            go(r.url?.scheme == "https" ? r : nil)
        }
    }

    private static func get(_ url: URL, _ token: String?, _ accept: String) throws -> Data {
        if url.isFileURL, Controller.test != nil { return try Data(contentsOf: url) }
        var q = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        q.setValue(accept, forHTTPHeaderField: "Accept")
        q.setValue("gmux", forHTTPHeaderField: "User-Agent")
        if let token, url.scheme == "https", url.host == "api.github.com" { q.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let session = URLSession(configuration: .ephemeral, delegate: Redirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let wait = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(Problem(errorDescription: "No answer from GitHub."))
        session.dataTask(with: q) { d, r, e in
            let code = (r as? HTTPURLResponse)?.statusCode ?? 0
            if let e { result = .failure(e) } else if code == 200, let d { result = .success(d) } else if code == 404 || code == 401 {
                result = .failure(Problem(errorDescription: "The releases cannot be seen from here. They are private: sign in with “gh auth login”."))
            } else { result = .failure(Problem(errorDescription: "GitHub answered with error \(code).")) }
            wait.signal()
        }.resume()
        wait.wait()
        return try result.get()
    }

    /// The new app takes this one's place in one step; there is never none.
    @discardableResult
    func install() -> Bool {
        guard let r = ready else { return false }
        ready = nil
        let me = Bundle.main.bundleURL
        guard (try? Updater.check(r.app)) != nil, renamex_np(r.app.path, me.path, UInt32(RENAME_SWAP)) == 0 else { return false }
        let to = Updater.kept.appendingPathComponent("\(Updater.version)-\(getpid())")
        try? FileManager.default.createDirectory(at: Updater.kept, withIntermediateDirectories: true)
        // On another disk it cannot be moved in one step, and stays where it is.
        if rename(r.app.deletingLastPathComponent().path, to.path) != 0 { NSLog("gmux update: the replaced app stays in %@", r.app.path) }
        return true
    }

    /// Sessions belong to the service and do not notice.
    func restart(background: Bool) {
        guard install() else {
            if !background { tell("gmux could not be updated", "Nothing was changed. It will be tried again later.") }
            return onReady()
        }
        if Updater.open(Bundle.main.bundleURL, arguments: background ? ["-n", "-g"] : ["-n"], background: background) { NSApp.terminate(nil) }
    }

    /// Opens an app as soon as this one is gone, and runs `then`.
    @discardableResult
    static func open(_ app: URL, arguments: [String], background: Bool = false, then: String = ":", disk: String = "") -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        var open = arguments
        for (k, v) in environment where k.hasPrefix("GMUX_") && k != "GMUX_SESSION" { open += ["--env", k + "=" + v] }
        open.append(app.path)
        if background { open += ["--args", "--background"] }
        p.arguments = ["-c", "while kill -0 $0 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$@\"; " + then, String(getpid())] + open
        p.environment = environment.merging(["DISK": disk]) { $1 }
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        return (try? p.run()) != nil
    }
}

extension Controller {
    func startUpdates() {
        updater.wanted = { [weak self] in self?.world.layout.on("update") ?? false }
        updater.onReady = { [weak self] in self?.updateReady() }
        updater.start()
    }

    /// With no window open nobody notices; otherwise the person says when.
    func updateReady() {
        sidebar.offer(updater.ready.map { "gmux \($0.version) is ready. Click to restart the app; sessions keep running." })
        if updater.ready != nil, !window.isVisible, !window.isMiniaturized, !peek.isVisible, NSApp.modalWindow == nil { updater.restart(background: true) }
    }

    @objc func updateNow() { updater.restart(background: !window.isVisible) }

    @objc func checkForUpdates() {
        updater.look { [self] r in
            switch r {
            case .success(let v?): tell("gmux \(v) is ready", "The app restarts in a moment. Your sessions keep running.", "Restart gmux") { [self] in updateNow() }
            case .success(nil): tell("gmux is up to date", "Version \(Updater.version)")
            case .failure(let e): tell("Could not check for updates", e.localizedDescription)
            }
        }
    }
}

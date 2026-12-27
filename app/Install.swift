import AppKit

/// Opened from the disk image, gmux offers to put itself into Applications.
/// Run from there it could not update, and the service would hold the disk.
enum Install {
    private static let home = URL(fileURLWithPath: (Controller.test == "install" ? ProcessInfo.processInfo.environment["GMUX_APPS"] : nil) ?? "/Applications")
    private static let me = Bundle.main.bundleURL

    /// macOS may run a downloaded app from a hidden copy; then the disk is the one with our name.
    static var needed: Bool {
        guard Controller.test == nil || Controller.test == "install" else { return false }
        return me.path.hasPrefix("/Volumes/gmux") || me.path.contains("/AppTranslocation/") && FileManager.default.fileExists(atPath: "/Volumes/gmux/gmux.app")
    }

    private static func version(_ app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

    /// Does not come back: another copy runs afterwards, or none.
    static func offer() -> Never {
        let app = home.appendingPathComponent("gmux.app"), old = version(app)
        let newer = old.map { $0.compare(Updater.version, options: .numeric) == .orderedAscending } ?? true
        let a = NSAlert()
        a.messageText = old == nil ? "Install gmux?" : newer ? "Update gmux to \(Updater.version)?" : "gmux \(old!) is installed already"
        a.informativeText = newer ? "It moves into your Applications folder and opens from there." + (old == nil ? "" : " Your sessions run on.") : "It opens from your Applications folder."
        a.addButton(withTitle: old == nil ? "Install and Open" : newer ? "Update and Open" : "Open")
        a.addButton(withTitle: "Quit")
        NSApp.activate()
        if Controller.test == nil, a.runModal() != .alertFirstButtonReturn { exit(0) }
        if newer {
            do { try put(app) } catch {
                let e = NSAlert()
                e.messageText = "gmux could not be installed"
                e.informativeText = error.localizedDescription + "\n\nDrag it into Applications in the window of the disk image instead."
                if Controller.test == nil { e.runModal() } else { print("failed:", error) }
                exit(1)
            }
        }
        let disk = me.path.hasPrefix("/Volumes/") ? "/" + me.pathComponents[1...2].joined(separator: "/") : "/Volumes/gmux"
        Updater.open(app, arguments: ["-n"], then: "/usr/bin/hdiutil detach -quiet \"$DISK\"", disk: disk)
        exit(0)
    }

    private static func put(_ app: URL) throws {
        // Its window goes; service and programs stay.
        let others = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == app.path && $0.processIdentifier != getpid() }
        others.forEach { $0.terminate() }
        for _ in 0..<50 where others.contains(where: { kill($0.processIdentifier, 0) == 0 }) { RunLoop.current.run(until: Date() + 0.1) }
        let files = FileManager.default, new = home.appendingPathComponent(".gmux-\(getpid())")
        defer { try? files.removeItem(at: new) }
        try files.createDirectory(at: new, withIntermediateDirectories: false)
        let copy = new.appendingPathComponent("gmux.app")
        try files.copyItem(at: me, to: copy)
        // macOS has checked it before it ran. With the mark it would run from a hidden copy again.
        let x = Process()
        x.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        x.arguments = ["-dr", "com.apple.quarantine", copy.path]
        try x.run()
        x.waitUntilExit()
        func failed() -> Error { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard files.fileExists(atPath: app.path) else {
            if rename(copy.path, app.path) != 0 { throw failed() }
            return
        }
        if renamex_np(copy.path, app.path, UInt32(RENAME_SWAP)) != 0 { throw failed() }
        // A service may run from the replaced one, see `Service.tidy`.
        try files.createDirectory(at: Updater.kept, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = rename(new.path, Updater.kept.appendingPathComponent("\(version(copy) ?? "0")-\(getpid())").path)
    }
}

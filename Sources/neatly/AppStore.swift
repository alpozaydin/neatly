import AppKit
import NeatlyCore
import ServiceManagement

/// The App Store version runs in Apple's sandbox: it may only open folders you give it. neatly asks once for your
/// home folder (so it can name downloads and screenshots and file them where they belong) and remembers it.
/// Folders you pick outside it (a USB drive, a server) are remembered too. Outside the sandbox (the DMG, Terminal
/// and Homebrew versions) all of this does nothing.
@MainActor
enum FolderAccess {
    private static let key = "homeFolderBookmark"
    private static let foldersKey = "folderBookmarks"   // [[path, bookmark]], most recent last
    private static var active: URL?
    private static var opened = Set<String>()

    /// Allowed into your home folder? (Always, outside the sandbox.)
    static var granted: Bool { !Home.sandboxed || active != nil }

    /// Use the permissions you gave earlier, if any. Safe to call in every process (the Tidy window is one too).
    @discardableResult
    static func resume() -> Bool {
        guard Home.sandboxed else { return true }
        openRemembered()
        takeHandOver()
        if active != nil { return true }
        guard let data = UserDefaults.standard.data(forKey: key), let url = open(data, refresh: { UserDefaults.standard.set($0, forKey: key) })
        else { return false }
        active = url
        return true
    }

    /// Start using a saved permission. A stale one (the folder moved) is saved again in its new form.
    private static func open(_ data: Data, refresh: (Data) -> Void) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        if opened.contains(url.path) { return url }
        guard url.startAccessingSecurityScopedResource() else { return nil }
        opened.insert(url.path)
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            refresh(fresh)
        }
        return url
    }

    /// Inside your home folder (with permission for it) or Downloads: no extra permission needed.
    static func covers(_ url: URL) -> Bool {
        guard Home.sandboxed else { return true }
        let path = url.standardizedFileURL.path
        func inside(_ dir: URL) -> Bool { let d = dir.standardizedFileURL.path; return path == d || path.hasPrefix(d + "/") }
        return inside(Home.real.appending(path: "Downloads")) || (active != nil && inside(Home.real))
            || opened.contains { inside(URL(fileURLWithPath: $0)) }
    }

    // MARK: Folders you picked

    /// A folder you picked outside your home folder: keep the permission, so files can go there after neatly
    /// restarts too. The 30 most recent are kept.
    static func remember(_ url: URL) {
        guard Home.sandboxed, !covers(url),
              let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return }
        var list = (UserDefaults.standard.array(forKey: foldersKey) as? [[Any]]) ?? []
        list.removeAll { ($0.first as? String) == url.path }
        list.append([url.path, data])
        UserDefaults.standard.set(Array(list.suffix(30)), forKey: foldersKey)
        _ = open(data) { _ in }
        print("folder access: remembered \(url.path)")
    }

    private static func openRemembered() {
        let list = (UserDefaults.standard.array(forKey: foldersKey) as? [[Any]]) ?? []
        for entry in list {
            guard entry.count == 2, let path = entry[0] as? String, let data = entry[1] as? Data else { continue }
            _ = open(data) { fresh in
                var all = (UserDefaults.standard.array(forKey: foldersKey) as? [[Any]]) ?? []
                if let i = all.firstIndex(where: { ($0.first as? String) == path }) { all[i] = [path, fresh] }
                UserDefaults.standard.set(all, forKey: foldersKey)
            }
        }
    }

    // MARK: Handing files to the review window

    /// The review window is a separate process, and the sandbox doesn't pass on what you dropped or picked
    /// (a USB drive, a file from outside your home folder). Pass those permissions along: returns the
    /// environment for that process.
    static func handOver(_ paths: [String]) -> [String: String] {
        guard Home.sandboxed else { return [:] }
        let bookmarks = paths.map { URL(fileURLWithPath: $0) }.filter { !covers($0) }
            .compactMap { try? $0.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) }
        guard !bookmarks.isEmpty else { return [:] }
        let file = FileManager.default.temporaryDirectory.appending(path: "neatly-access-\(UUID().uuidString).plist")
        guard (try? PropertyListSerialization.data(fromPropertyList: bookmarks, format: .binary, options: 0).write(to: file)) != nil
        else { return [:] }
        return ["NEATLY_ACCESS": file.path]
    }

    /// In the review window: use the permissions the menu-bar copy passed along. Once: the file is deleted.
    private static func takeHandOver() {
        guard let path = ProcessInfo.processInfo.environment["NEATLY_ACCESS"], FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Data] else { return }
        for b in list { _ = open(b) { _ in } }
    }

    // MARK: Asking

    enum Answer { case allowed, notNow, wrongFolder }

    /// The folder window, with your home folder already selected.
    private static func pickHome(again: Bool) -> Answer {
        NSApp.activate()
        let p = NSOpenPanel()
        p.message = again ? "Please choose your home folder, “\(Home.real.lastPathComponent)”, then click Allow"
                          : "Allow neatly to name and file the files in your home folder"
        p.prompt = "Allow"
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.directoryURL = Home.real.deletingLastPathComponent()
        p.nameFieldStringValue = Home.real.lastPathComponent
        guard p.runModal() == .OK, let url = p.url else { return .notNow }
        // Your home folder, or a folder that contains it.
        let picked = url.standardizedFileURL.path, home = Home.real.standardizedFileURL.path
        guard home == picked || (home + "/").hasPrefix(picked.hasSuffix("/") ? picked : picked + "/"),
              let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil,
                                               relativeTo: nil) else { return .wrongFolder }
        UserDefaults.standard.set(data, forKey: key)
        resume()
        return .allowed
    }

    /// First start: explain, then let the person pick their home folder (already selected). Asks again if they
    /// picked something else; "Not Now" leaves neatly running with whatever it may open, and the neatly window
    /// and the menu offer to allow it later.
    static func ensure() {
        guard Home.sandboxed, !resume() else { return }
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Let neatly see your files"
        a.informativeText = "To name new screenshots and put files in the right folder, neatly needs access to your "
            + "home folder. Your files stay on your Mac.\n\nIn the next window, just click Allow."
        a.addButton(withTitle: "Continue")
        a.addButton(withTitle: "Not Now")
        guard a.runModal() == .alertFirstButtonReturn else { print("folder access: not now"); return }
        askNow()
    }

    /// Ask now (after "Not Now"): from the neatly window or the menu.
    static func askNow() {
        guard Home.sandboxed, active == nil else { return }
        var again = false
        while true {
            switch pickHome(again: again) {
            case .allowed: allowed(); return
            case .notNow: print("folder access: not now"); return
            case .wrongFolder: again = true
            }
        }
    }

    /// A folder neatly may not open even so (screenshots saved on another disk): ask for that one.
    static func ask(for dir: URL) {
        guard Home.sandboxed else { return }
        if active == nil { askNow(); return }
        NSApp.activate()
        let p = NSOpenPanel()
        p.message = "Allow neatly to open “\(dir.lastPathComponent)”"
        p.prompt = "Allow"
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.directoryURL = dir.deletingLastPathComponent()
        p.nameFieldStringValue = dir.lastPathComponent
        guard p.runModal() == .OK, let url = p.url else { return }
        remember(url)
        allowed()
    }

    /// Just allowed: folder ideas look at your folders again, and what the website version knew comes over.
    private static func allowed() {
        print("folder access: allowed")
        Destination.forgetIndex()
        importOnce()
        applyProfile()   // imported settings (countdown, lookups, appearance) take effect now, and the window shows them
    }

    /// Moving from the website version: its style, rules, chosen names and History come over, once.
    static func importOnce() {
        guard Home.sandboxed, active != nil, !UserDefaults.standard.bool(forKey: "importedWebsiteData") else { return }
        let old = DataImport.websiteVersionFolder
        // Only once it could be read (or there is none): a folder it may not open yet is tried again next time.
        if FileManager.default.fileExists(atPath: old.path),
           (try? FileManager.default.contentsOfDirectory(atPath: old.path)) == nil { return }
        let got = DataImport.merge(from: old, into: Correction.fileURL.deletingLastPathComponent())
        UserDefaults.standard.set(true, forKey: "importedWebsiteData")
        if !got.isEmpty {
            print("imported from the website version: \(got.joined(separator: ", "))")
            neatly.profile = StyleProfile.load() ?? neatly.profile
            applyProfile()
        }
    }
}

/// Open at login, the App Store way (System Settings → General → Login Items lists it). Only with your OK.
/// Since 0.7.1 it is a launchd agent inside the app (Contents/Library/LaunchAgents/dev.neatly.app.agent.plist,
/// KeepAlive when the exit isn't successful), not a plain login item: launchd also starts neatly again after an
/// App Store or TestFlight update or a crash. Quitting from the menu is a successful exit: it stays closed.
@MainActor
enum LoginItem {
    static let agent = SMAppService.agent(plistName: "dev.neatly.app.agent.plist")
    static var isOn: Bool { agent.status == .enabled || SMAppService.mainApp.status == .enabled }

    /// `handOver`: when this copy is the one launchd runs, turning it off would stop it. So a new copy is opened
    /// first; it takes over, then this one unregisters the agent and quits. (Uninstall quits anyway: no hand-over.)
    static func set(_ on: Bool, handOver: Bool = true) {
        if on {
            do { try agent.register() } catch { print("login item: \(error.localizedDescription)") }
            print("login item: on (\(agent.status.rawValue))")
            // Turned off in System Settings → Login Items earlier: only you can turn it back on there. Open that page.
            if agent.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            // launchd starts its own copy now (RunAtLoad): it takes over from this one (Lifecycle.start).
            return
        }
        try? SMAppService.mainApp.unregister()   // from before 0.7.1
        guard handOver, Lifecycle.underAgent else { unregisterAgent(); return }
        Lifecycle.onLeave = { unregisterAgent() }
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        c.arguments = ["--take-over"]
        c.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, error in
            guard let error else { return }
            print("login item: couldn't start the copy that takes over (\(error.localizedDescription))")
            DispatchQueue.main.async { MainActor.assumeIsolated { Lifecycle.onLeave = nil; unregisterAgent() } }
        }
    }

    private static func unregisterAgent() {
        do { try agent.unregister(); print("login item: off") } catch { print("login item: \(error.localizedDescription)") }
    }

    /// 0.7.0 and earlier used a plain login item, which nothing reopens after an update. Switch it to the agent
    /// (same consent, same Login Items entry). Then launchd's copy takes over from this one.
    static func upgrade() {
        guard Home.sandboxed, SMAppService.mainApp.status == .enabled else { return }
        do { try agent.register() } catch { print("login item upgrade: \(error.localizedDescription)"); return }
        guard agent.status == .enabled else { print("login item upgrade: agent \(agent.status.rawValue), kept the old one"); return }
        try? SMAppService.mainApp.unregister()
        print("login item: now reopens after updates")
    }

    /// Asked once, after the folder permission.
    static func offerOnce() {
        guard Home.sandboxed, !UserDefaults.standard.bool(forKey: "loginItemAsked") else { return }
        UserDefaults.standard.set(true, forKey: "loginItemAsked")
        NSApp.activate()
        let a = NSAlert()
        a.messageText = "Open neatly when you log in?"
        a.informativeText = "neatly lives in your menu bar and names new downloads and screenshots. "
            + "You can change this any time in neatly's settings."
        a.addButton(withTitle: "Open at Login")
        a.addButton(withTitle: "Not Now")
        if a.runModal() == .alertFirstButtonReturn { set(true) }
    }
}

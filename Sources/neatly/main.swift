import Foundation
import AppKit
import NeatlyCore

let usage = """
usage: neatly [options] <file or folder>...
  Suggests short names for badly named files. Changes nothing unless --apply is given.

  --apply      rename the files
  --force      suggest even for names that already look fine (never overrides a name you chose)
  --why        show the evidence, and why files were skipped
  --watch      wait for new files in the folder and suggest names as they arrive
  --where      also suggest a folder to move each file to
  --ask        with --watch: show a popup for each file (Rename & Move / Rename Only / Keep Original)
  --menubar    with --watch: show the menu-bar icon (Tidy, options, Pause; drop files or folders on it)
  --screenshots  with --watch: also name new screenshots where macOS saves them, with an Undo pill
  --timeout N  with --ask: no answer after N seconds = keep the new name in Downloads (default 5, 0 = wait)
  service install|uninstall   run "--watch ~/Downloads --ask" in the background, starting at login
  --offline    no network lookups (arXiv)
  --no-model   don't use the on-device model
  tidy [folder]  review window: name every badly named file in a folder (Desktop by default), then Rename
  undo <file>  undo neatly's last rename of a file, one step at a time  (undo --last: the last tidy)
  keep <file>  mark a name as yours: never suggest for it again
  learn <folder>...  learn your naming style from names you already chose (reads names only)
  style        show or set the naming style: --length short|standard|detailed, --case lower|title,
               --sep dash|underscore|space, --date none|prefix|suffix, --app on|off,
               --general specific|keep  (--reset to delete)
  --version    print the version
  stats        how often you saved the suggestion unchanged, your recent edits, and what neatly does without asking
  feedback     learn from files neatly named that you renamed, moved or undid since (the app does this by itself)
"""

setvbuf(stdout, nil, _IOLBF, 0)
migrateFromOldName()   // write log lines immediately, even when not in a terminal
var args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn_") }   // Finder's process id
/// Started to take over from the copy that runs (turning "Open at login" off, see LoginItem). Tests use it too.
let takeOverArg = args.contains("--take-over")
args.removeAll { $0 == "--take-over" }
#if APPSTORE
// The App Store version is one app: opening it runs the menu-bar icon and both watchers (no background service).
/// Opened with no arguments: by you (Spotlight, Launchpad, Finder) or at login. See AppDelegate.
let openedAsApp = args.isEmpty
if args.isEmpty { args = ["--watch", Home.real.appending(path: "Downloads").path, "--ask", "--screenshots", "--menubar"] }
// Started by the website version's login item (left from before, it now finds this copy in Applications)? This copy
// runs by itself ("Open at login"): a second one would mean two icons and two popups for every file. Exiting would
// only make launchd start it again, so it stays idle.
if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == "dev.neatly.watch" {
    print("started by the website version's login item, not by this app: staying idle (one copy runs). To remove that "
          + "login item: launchctl bootout gui/\(getuid())/dev.neatly.watch; rm ~/Library/LaunchAgents/dev.neatly.watch.plist")
    while true { sleep(86_400) }
}
#endif
FolderAccess.resume()   // App Store version: the folder permission you gave (every process, Tidy windows too)
let version = "0.7.1"
if (args.isEmpty && !AppBundle.isRunningInside) || args.contains("-h") || args.contains("--help") { print(usage); exit(0) }
if args.first == "--version" { print("neatly \(version)"); exit(0) }
#if !APPSTORE
// Just updated? Count this start before anything else runs: a new version that crashes while starting up must
// still be noticed (and replaced by the one before).
if args.contains("--watch") { Updater.checkHealth() }
#endif

if args.first == "dialog" { runDialog(Array(args.dropFirst())) }   // the popup, started by the watcher
if args.first == "toast" { runToast(Array(args.dropFirst())) }     // the screenshot pill

if args.first == "learn" {
    let roots = args.dropFirst().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    guard !roots.isEmpty else { print("usage: neatly learn <folder>..."); exit(1) }
    let (overall, agreement, folders) = StyleProfile.learn(roots: roots)
    func describe(_ p: StyleProfile) -> String {
        let sep = p.separator == " " ? "spaces" : "'\(p.separator)'"
        return "\(sep), \(p.lowercase ? "lowercase" : "Title Case")" + (p.suffix.map { ", ends with \($0)" } ?? "")
            + "  → e.g. \(p.render("transcript-fall26"))"
    }
    let home = Home.real.path
    for f in folders {
        print("\(f.folder.replacingOccurrences(of: home, with: "~"))  (\(f.profile.learnedFrom) names)")
        print("    \(describe(f.profile))")
    }
    let saved = overall   // separator + case only: a suffix like your initials belongs to one folder, not all
    print("\nmost folders (\(Int(agreement * 100))% of \(folders.count)): \(describe(saved))")
    if args.contains("--dry-run") { exit(0) }
    if agreement < 0.6 {
        print("\nYour folders use different styles, so nothing was saved.")
        print("Run it on the folders whose style you want for downloads, e.g.: neatly learn ~/courses-fall26")
        exit(0)
    }
    // Only the style it learned: your other settings, rules and choices stay.
    var p = StyleProfile.load() ?? StyleProfile()
    p.separator = saved.separator; p.lowercase = saved.lowercase; p.suffix = saved.suffix
    p.learnedFrom = saved.learnedFrom; p.examples = saved.examples
    try p.save()
    print("saved to \(StyleProfile.fileURL.path.replacingOccurrences(of: home, with: "~"))")
    exit(0)
}

// Bring over another copy's style, rules, chosen names and History (the App Store version does this by itself once).
if args.first == "import-data" {
    let from = args.count > 1 ? Home.expand(args[1]) : DataImport.websiteVersionFolder
    let got = DataImport.merge(from: from, into: Correction.fileURL.deletingLastPathComponent())
    print(got.isEmpty ? "nothing to import" : "imported: " + got.joined(separator: ", "))
    exit(0)
}

if args.first == "style" {
    if args.contains("--reset") { try? FileManager.default.removeItem(at: StyleProfile.fileURL); print("style reset"); exit(0) }
    var p = StyleProfile.load() ?? .standard
    var changed = false
    func value(_ flag: String) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        changed = true; return args[i + 1].lowercased()
    }
    if let v = value("--length") {
        guard let l = StyleProfile.Length(rawValue: v) else { print("--length short|standard|detailed"); exit(1) }
        p.length = l
    }
    if let v = value("--date") {
        guard v == "none" || StyleProfile.DatePosition(rawValue: v) != nil else { print("--date none|prefix|suffix"); exit(1) }
        p.date = StyleProfile.DatePosition(rawValue: v)
    }
    if let v = value("--case") {
        guard ["lower", "title"].contains(v) else { print("--case lower|title"); exit(1) }
        p.lowercase = v == "lower"
    }
    if let v = value("--sep") {
        guard let sep = ["dash": "-", "underscore": "_", "space": " "][v] else { print("--sep dash|underscore|space"); exit(1) }
        p.separator = sep
    }
    if let v = value("--app") { p.appName = v == "on" }
    if let v = value("--copy") { p.copyScreenshots = v == "on" }
    if let v = value("--general") {
        guard ["specific", "keep"].contains(v) else { print("--general specific|keep"); exit(1) }
        p.generalNames = v == "keep" ? false : nil
    }
    if changed { try p.save() }
    let sep = ["-": "dash", "_": "underscore", " ": "space"][p.separator] ?? p.separator
    print("""
    length  \(p.len.rawValue)        (--length short|standard|detailed)
    case    \(p.lowercase ? "lower" : "title")          (--case lower|title)
    sep     \(sep)           (--sep dash|underscore|space)
    date    \(p.date?.rawValue ?? "none")           (--date none|prefix|suffix)
    app     \(p.appName == true ? "on" : "off")            (--app on|off: screenshots end with the app they were taken in)
    copy    \(p.copyScreenshots == true ? "on" : "off")            (--copy on|off: new screenshots also go to the clipboard)
    general \(p.generalNames == false ? "keep" : "specific")      (--general specific|keep: "transcript.pdf" gets a specific name, or stays)
    """ + (p.suffix.map { "\nsuffix  \($0)" } ?? ""))
    print("\nexample: \(p.render(p.len == .short ? "hot-honey-cornbread" : p.len == .standard ? "hot-honey-cornbread-recipe" : "hot-honey-cornbread-recipe-10-inch-skillet", date: Date(), app: "Safari"))")
    exit(0)
}

let serviceLabel = "dev.neatly.watch"
var servicePlist: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(serviceLabel).plist") }

func launchctl(_ a: [String]) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = a
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
}

/// Build neatly.app from this binary, link the `neatly` command to it, and run it at login.
/// The service runs the app's own binary: macOS shows "neatly" (with its icon) when it asks for folder
/// access, and asks again only when the app is updated.
@MainActor func installService() throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let uid = getuid()
    let me = selfExecutable
    let exe = try AppBundle.build(from: me, version: version)
    try pointService(to: exe)
}

/// Write the login item for the app program at `exe`, link the `neatly` command to it, and (re)start it.
/// Also used when you moved neatly.app: opening it from its new place points everything there.
/// The program the login item starts (nil = there's no login item).
@MainActor func serviceProgram() -> String? {
    guard let d = try? Data(contentsOf: servicePlist),
          let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
    return (p["ProgramArguments"] as? [String])?.first
}

@MainActor func pointService(to exe: URL) throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let uid = getuid()
    // The command line: ~/.local/bin/neatly → the app's binary (replaces an older copied binary).
    let link = home.appending(path: ".local/bin/neatly")
    try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: exe)

    let log = home.appending(path: "Library/Logs/neatly.log").path
    // A real property list, not text: a folder like "Apps & Tools" in the path would break hand-written XML.
    let plist: [String: Any] = [
        "Label": serviceLabel,
        "ProgramArguments": [exe.path, "--watch", home.path + "/Downloads", "--ask", "--screenshots", "--menubar"],
        "RunAtLoad": true, "KeepAlive": true,
        "StandardOutPath": log, "StandardErrorPath": "/dev/null",
    ]
    try FileManager.default.createDirectory(at: servicePlist.deletingLastPathComponent(), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: servicePlist, options: .atomic)
    for oldName in ["namer", "filed"] {   // earlier names of this project: stop and remove their service and binary
        launchctl(["bootout", "gui/\(uid)/dev.\(oldName).watch"])
        try? FileManager.default.removeItem(at: servicePlist.deletingLastPathComponent().appending(path: "dev.\(oldName).watch.plist"))
        try? FileManager.default.removeItem(at: home.appending(path: ".local/bin/\(oldName)"))
    }
    migrateFromOldName()   // again: the old service may have written while it was still running
    launchctl(["bootout", "gui/\(uid)/\(serviceLabel)"])
    launchctl(["bootstrap", "gui/\(uid)", servicePlist.path])
}

/// Remove the app, the login item and the `neatly` command, then stop the service (which may be this very
/// program: that's why stopping comes last). Your files, names and settings are left as they are.
@MainActor func uninstallEverything() {
    try? FileManager.default.removeItem(at: servicePlist)
    let link = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/neatly")
    if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))?.contains("neatly.app") == true {
        try? FileManager.default.removeItem(at: link)
    }
    AppBundle.remove()
    launchctl(["bootout", "gui/\(getuid())/\(serviceLabel)"])
}

/// Show the running copy's window. Just started (it wasn't running)? It needs a few seconds before it listens:
/// keep asking until it says the window is up (at most 15 s), so the first open from Spotlight always works.
@MainActor func askRunningCopyToShowWindow() {
    final class Flag: @unchecked Sendable { var on = false }
    let shown = Flag()
    let center = DistributedNotificationCenter.default()
    let token = center.addObserver(forName: HomeWindow.shownNotification, object: nil, queue: nil) { _ in shown.on = true }
    let until = Date().addingTimeInterval(15)
    while !shown.on && Date() < until {
        center.postNotificationName(HomeWindow.showNotification, object: nil, userInfo: nil, deliverImmediately: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    }
    center.removeObserver(token)
}

// Opened from Finder, Spotlight or Launchpad (no arguments): make sure it's running, then get out of the way.
// The service is the one copy that shows the menu-bar icon; opening the app never starts a second one.
// Bring this copy's neatly.app (Info.plist, icon, Finder menu) up to date — what the app does by itself at start.
if args.first == "refresh-app" { AppBundle.refreshIfStale(); exit(0) }

// Tests: pass files to the running copy the way a just-started app does.
if args.first == "forward-open" { FinderHandoff.forward(Array(args.dropFirst())); exit(0) }
// Tests: ask the running copy for its window the way the app does when you open it (Spotlight, Launchpad).
if args.first == "show-window" { askRunningCopyToShowWindow(); exit(0) }

if args.isEmpty && AppBundle.isRunningInside {
    // Opened from Finder with files ("Open With", or the "Rename with neatly" service)? Catch them first.
    let handed = FinderHandoff.collect()
    // Moved neatly.app (or the login item points at a copy that's gone)? Point the login item here.
    // Opened straight from the disk image: that's the installer. Keep the installed app if there is one,
    // else install into Applications (a login item pointing into /Volumes stops working after Eject).
    let serviceRuns = serviceProgram()
    let fromDiskImage = AppBundle.runningBundle == nil
    if fromDiskImage, serviceRuns == nil || !FileManager.default.isExecutableFile(atPath: serviceRuns!) {
        try? installService()
    } else if !fromDiskImage, FileManager.default.fileExists(atPath: servicePlist.path), serviceRuns != selfExecutable.path {
        try? pointService(to: selfExecutable)
    } else if FileManager.default.fileExists(atPath: servicePlist.path) {
        launchctl(["bootstrap", "gui/\(getuid())", servicePlist.path])          // no-op if already loaded
        launchctl(["kickstart", "gui/\(getuid())/\(serviceLabel)"])           // starts it only if not running
    } else {
        try? installService()
    }
    // Files from Finder → the running copy opens the review window for them. Otherwise: show its window.
    if !handed.isEmpty { FinderHandoff.forward(handed.map(\.path)); exit(0) }
    askRunningCopyToShowWindow()
    exit(0)
}

// Tests: the rename-or-keep decision for bare names (no file is read or touched).
if args.first == "decide" {
    for n in args.dropFirst() {
        let d = Decision.make(for: URL(fileURLWithPath: "/nonexistent-neatly/" + n), general: StyleProfile.load()?.generalNames != false)
        print("\(d.shouldRename ? "rename" : "keep  ")  \(n)   (\(d))")
    }
    exit(0)
}

// Do the one-time setup now (the app does this by itself after installing or updating; tests call it first).
if args.first == "warmup" {
    let t = Date(); await Neatly.warmUp(); print("ready after \(Int(Date().timeIntervalSince(t))) s"); exit(0)
}

// Check for an update now (also used by tests with a fake release): neatly update
#if !APPSTORE
if args.first == "update" {
    if let v = await Updater.checkOnce() { print("updated to neatly \(v)") } else { print("neatly \(Updater.current) is up to date") }
    exit(0)
}
#endif

// Tests: build the app into NEATLY_APP_DIR without touching the login item.
if args.first == "app-bundle" {
    let me = selfExecutable
    print(try AppBundle.build(from: me, version: version).path)
    exit(0)
}

#if APPSTORE
if args.first == "service" { print("The App Store version opens at login from its settings; there's no service to install."); exit(0) }
#endif
if args.first == "service" {
    switch args.dropFirst().first {
    case "install":
        try installService()
        print("neatly is in \(AppBundle.location.path) and in your menu bar.")
        print("It watches ~/Downloads (asks before filing) and names new screenshots. Log: ~/Library/Logs/neatly.log")
        print("Stop it any time: neatly service uninstall")
    case "uninstall":
        uninstallEverything()
        print("stopped and removed (the app, the login item and the neatly command)")
    default: print("usage: neatly service install|uninstall")
    }
    exit(0)
}

// How often are the suggestions right? The honest metric: popups you saved without changing anything.
if args.first == "stats" {
    let log = Correction.all()
    let all = log.filter { $0.later != true }
    let answered = all.filter { $0.auto != true }
    guard !all.isEmpty else { print("no popups answered yet"); exit(0) }
    func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : "\(Int((Double(a) / Double(b) * 100).rounded()))%" }
    let left = answered.filter { $0.chosen.isEmpty }
    let saved = answered.filter { !$0.chosen.isEmpty }
    let nameOK = saved.filter { $0.chosen == $0.suggested }
    let withFolder = saved.filter { $0.suggestedFolder != nil || $0.chosenFolder != nil }
    let folderOK = withFolder.filter { $0.chosenFolder == $0.suggestedFolder }
    let both = saved.filter { $0.chosen == $0.suggested && $0.chosenFolder == $0.suggestedFolder }
    let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
    print("\(all.count) popups since \(f.string(from: all.map(\.date).min()!))  (\(all.count - answered.count) auto-saved, not counted)\n")
    print("ACCEPTED  \(pct(both.count, answered.count))  saved without any change: \(both.count) of \(answered.count) answered")
    print("  name    \(pct(nameOK.count, saved.count))  kept the suggested name (\(nameOK.count)/\(saved.count) saves)")
    print("  folder  \(pct(folderOK.count, withFolder.count))  kept the suggested folder (\(folderOK.count)/\(withFolder.count))")
    print("  left as is: \(left.count)\n")
    print("BY PATH   saves  name kept")
    func bucket(_ v: String) -> String { v.hasPrefix("rules") ? "rules" : v.hasPrefix("model") ? "model" : v == "kept" ? "name ok" : "other" }
    for b in ["rules", "model", "name ok", "other"] {
        let g = saved.filter { bucket($0.via) == b }
        guard !g.isEmpty else { continue }
        let ok = g.filter { $0.chosen == $0.suggested }.count
        print("  \(b.padding(toLength: 8, withPad: " ", startingAt: 0))  \(String(g.count).padding(toLength: 5, withPad: " ", startingAt: 0))  \(pct(ok, g.count))")
    }
    let now = Lessons.rightFirstTime(log: log), before = Lessons.rightFirstTime(log: log, until: Date().addingTimeInterval(-30 * 86_400))
    if now.of > 0 {
        print("\nRIGHT FIRST TIME (last 30 days): \(pct(now.right, now.of)) of \(now.of) download names"
              + (before.of > 0 ? "   (30 days before: \(pct(before.right, before.of)) of \(before.of))" : ""))
    }
    let later = log.filter { $0.later == true }
    if !later.isEmpty {
        print("\nLATER (renamed, moved or undone after neatly named it): \(later.count)")
        for c in later.suffix(5) { print("  \(c.suggested)  →  \(c.chosen.isEmpty ? "undone" : c.chosen)\(c.chosenFolder.map { "  in \(Destination.short(URL(fileURLWithPath: $0)))" } ?? "")") }
    }
    let habits = Habits.all(log: log, askAgain: StyleProfile.load()?.askAgain ?? [:])
    if !habits.isEmpty {
        print("\nHABITS    yes  edited  left   next time")
        for h in habits.prefix(12) {
            let next = h.plan == .renameQuietly ? "rename without asking" : h.plan == .leaveQuietly ? "leave without asking" : "ask"
            print("  \(h.situation.padding(toLength: 28, withPad: " ", startingAt: 0)) \(String(h.yes).padding(toLength: 4, withPad: " ", startingAt: 0)) \(String(h.edited).padding(toLength: 7, withPad: " ", startingAt: 0)) \(String(h.left).padding(toLength: 6, withPad: " ", startingAt: 0)) \(next)")
        }
    }
    let edits = saved.filter { $0.chosen != $0.suggested }.suffix(8)
    if !edits.isEmpty {
        print("\nRECENT EDITS (what to fix next)")
        for c in edits { print("  \(c.suggested)  →  \(c.chosen)   [\(bucket(c.via))]") }
    }
    exit(0)
}

// What became of the files neatly named: renamed, moved or undone since. The menu-bar app does this every half hour.
if args.first == "feedback" {
    let lessons = Feedback.sweep()
    for c in lessons {
        let what = c.chosen.isEmpty ? "undone" : c.chosen != c.suggested ? "renamed to \(c.chosen)" : "kept the name"
        print("\(c.suggested): \(what)\(c.chosenFolder.map { ", moved to \(Destination.short(URL(fileURLWithPath: $0)))" } ?? "")")
    }
    if lessons.isEmpty { print("nothing new") }
    exit(0)
}

if args.first == "keep" {
    for p in args.dropFirst() { Decision.markKeep(URL(fileURLWithPath: p)); print("keeping: \(p)") }
    exit(0)
}

if args.first == "undo", args.dropFirst().first == "--last" {
    print("put back \(Tidy.undoLast()) name(s) from the last tidy"); exit(0)
}

if args.first == "undo" {
    for p in args.dropFirst() {
        let url = URL(fileURLWithPath: p)
        do {
            if let back = try Rename.undo(url) { print("\(url.lastPathComponent)  →  \(back.lastPathComponent)") }
            else { print("\(url.lastPathComponent): no original name recorded") }
        } catch { print("\(url.lastPathComponent): \(error.localizedDescription)") }
    }
    exit(0)
}

@MainActor func flag(_ f: String) -> Bool {
    guard let i = args.firstIndex(of: f) else { return false }
    args.remove(at: i); return true
}
let screenshots = flag("--screenshots")
let menuBar = flag("--menubar")
let apply = flag("--apply"), force = flag("--force"), why = flag("--why"), watch = flag("--watch"), ask = flag("--ask"), whereTo = flag("--where")
var neatly = Neatly()
neatly.profile = StyleProfile.load() ?? .standard
let offline = flag("--offline")
neatly.useNetwork = !offline && neatly.profile.onlineLookups != false
neatly.useModel = !flag("--no-model")
var timeout = neatly.profile.countdown ?? 5   // set in the neatly window, or --timeout N
var timeoutGiven = false
if let i = args.firstIndex(of: "--timeout"), i + 1 < args.count, let n = Int(args[i + 1]) {
    timeout = max(0, n); args.removeSubrange(i...(i + 1)); timeoutGiven = true
}
/// When nobody answers a download popup: keep the new name in Downloads (default), or change nothing at all
/// (set in the neatly window, or --leave-if-away).
let leaveFlag = flag("--leave-if-away")
var leaveWhenAway = leaveFlag || neatly.profile.leaveIfAway == true

/// When style.json was last written by this copy: a newer file was changed from outside (`neatly style` in
/// Terminal, an import) and is read again.
var profileStamp = StyleProfile.modified()

/// Settings kept outside the profile while neatly runs, worked out again after the profile changed underneath
/// (the App Store version bringing over the website version's settings, `neatly style` in Terminal).
@MainActor func applyProfile() {
    neatly.useNetwork = !offline && neatly.profile.onlineLookups != false
    if !timeoutGiven { timeout = neatly.profile.countdown ?? 5 }
    leaveWhenAway = leaveFlag || neatly.profile.leaveIfAway == true
    Appearance.apply(neatly.profile.appearance)
    if HomeWindow.shared.window != nil { HomeWindow.shared.model.reload() }
    profileStamp = StyleProfile.modified()
}

enum Answer { case save(name: String, folder: URL?, auto: Bool), keep, trash, noAnswer }

func osascript(_ script: String) -> (ok: Bool, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", script]
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return (false, "") }
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
}

/// The dialog (see Dialog.swift). Save = the name in the field, in the shown folder. Choose Folder… = pick a folder and save there.
/// Leave as is = no change. No answer within `timeout` seconds = Save (or nothing at all, with `leaveWhenAway`),
/// so agents downloading files never wait on a click.
@MainActor func askUser(file: String, suggestion: String, folder: URL?, path: URL? = nil, duplicate: URL? = nil,
                        pinned: Bool = false, moveOnly: Bool = false, leave: Bool = false) async -> Answer {
    // Shown inside neatly and awaited, so the menu-bar icon stays responsive while it's open.
    let reply = await InApp.ask(file: file, suggestion: suggestion, folder: folder, seconds: timeout, path: path,
                                duplicate: duplicate, pinned: pinned, leave: leaveWhenAway || leave, moveOnly: moveOnly)
    let parts = reply.trimmingCharacters(in: .newlines).components(separatedBy: "\t")
    if parts.first == "keep" { return .keep }
    if parts.first == "trash" { return .trash }
    guard parts.first == "save", parts.count >= 3 else { return .noAnswer }
    let typed = parts[1].trimmingCharacters(in: .whitespaces)
    let shown: URL? = parts[2].isEmpty ? nil : URL(fileURLWithPath: parts[2])

    // Power users can still type a path: "~/somewhere/name", or "~/somewhere/" to keep the suggested name.
    // Anything else is a name: "Invoice 11/2026" becomes "Invoice 11-2026", not a folder called "Invoice 11".
    let typedPath = typed.hasPrefix("~/") || typed.hasPrefix("/")
    var name = typed
    var chosenFolder: URL? = shown
    if typedPath {
        // Your real home, also in the App Store version (where "~" would mean the app's own hidden folder).
        let expanded = typed.hasPrefix("~/") ? Destination.homeRoot.appending(path: String(typed.dropFirst(2))).path : typed
        if typed.hasSuffix("/") {
            name = suggestion; chosenFolder = URL(fileURLWithPath: expanded)
        } else {
            name = (expanded as NSString).lastPathComponent
            chosenFolder = URL(fileURLWithPath: (expanded as NSString).deletingLastPathComponent)
        }
    }
    // Compare real paths: /tmp and /private/tmp (or a symlinked home) are the same place.
    let home = Destination.homeRoot.resolvingSymlinksInPath()
    // A typed path must be inside your home. A folder you picked in the picker, one of your rules, or a folder
    // neatly learned from you is yours to choose (another drive, iCloud…).
    if typedPath, let f = chosenFolder?.resolvingSymlinksInPath(), !(f.path + "/").hasPrefix(home.path + "/") { chosenFolder = nil }
    if let f = chosenFolder?.resolvingSymlinksInPath(), f == home.appending(path: "Downloads").resolvingSymlinksInPath() {
        chosenFolder = nil                                                                 // picked Downloads = stay
    }
    return .save(name: name, folder: chosenFolder, auto: parts.count > 3 && parts[3] == "auto")
}

if args.first == "tidy" {
    var rest = Array(args.dropFirst())
    // tidy --list <file>: one path per line (from the menu-bar app, for more files than a command line holds).
    if let i = rest.firstIndex(of: "--list"), i + 1 < rest.count {
        let file = URL(fileURLWithPath: rest[i + 1])
        let listed = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        try? FileManager.default.removeItem(at: file)
        rest.removeSubrange(i...(i + 1)); rest += listed
    }
    let targets = !rest.isEmpty ? rest.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                                : [screenshotFolder()]
    TidyWindow(paths: targets, neatly: neatly).run()
}

/// The one-time setup (text reader, classifier, embeddings, model: ~50 s on a fresh install). Files that arrive
/// meanwhile wait for it instead of racing it — racing made the first screenshot after installing time out.
@MainActor
enum Warm {
    private static var task: Task<Void, Never>?
    static func start() { if task == nil { task = Task.detached { await Neatly.warmUp() } } }
    static func ready() async { await task?.value }
}

/// Run `neatly <args>` (popup, pill) without blocking the watchers; returns what it printed.
func helper(_ a: [String]) async -> String {
    await withCheckedContinuation { (done: CheckedContinuation<String, Never>) in
        let p = Process()
        p.executableURL = selfExecutable
        p.arguments = a
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { _ in
            done.resume(returning: String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
        if (try? p.run()) == nil { done.resume(returning: "") }
    }
}

/// Where macOS saves screenshots (System Settings or Cmd-Shift-5 → Options), Desktop by default.
func screenshotFolder() -> URL {
    if let d = ProcessInfo.processInfo.environment["NEATLY_SCREENSHOT_DIR"] { return URL(fileURLWithPath: d) }   // tests
    let home = Home.real
    // The sandboxed App Store version can't read another app's settings directly, but can read the file.
    let file = home.appending(path: "Library/Preferences/com.apple.screencapture.plist")
    let saved = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        ?? (NSDictionary(contentsOf: file)?["location"] as? String)
    if let loc = saved, !loc.isEmpty {
        let u = Home.expand(loc)
        if FileManager.default.fileExists(atPath: u.path) { return u }
    }
    return home.appending(path: "Desktop")
}

/// "Screenshot 2026-…", "Screen Shot …", "Screen Recording …" and the same in other languages and tools.
func isScreenshot(_ name: String) -> Bool {
    ["Screenshot ", "Screen Shot ", "CleanShot ", "Ekran Resmi ", "Bildschirmfoto ", "Capture d’écran ", "Captura de pantalla ",
     "Schermafbeelding ", "Istantanea schermo ",
     "Screen Recording ", "Ekran Kaydı ", "Bildschirmaufnahme ", "Enregistrement de l’écran ", "Grabación de pantalla ",
     "Schermopname ", "Registrazione schermo "].contains { name.hasPrefix($0) }
}

/// Screenshots are named the moment they're taken, in place: no popup, no folder question. A pill shows the
/// new name with Undo. The app you were in when you took it is remembered (for the optional "… in Safari").
@MainActor func watchScreenshots(_ dir: URL) async {
    // Not allowed to look (the App Store version before you allow it): say so in the neatly window, keep checking.
    // Once allowed, the screenshots already there are old ones, not new.
    var blind = false, regained = false
    func listing() -> [String: Int] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            if !blind { blind = true; noAccess.insert(dir.path); print("neatly can't see \(dir.path) (screenshots): no permission") }
            return [:]
        }
        if blind { blind = false; regained = true; noAccess.remove(dir.path); print("access to \(dir.path) is back") }
        var out: [String: Int] = [:]
        for name in names where isScreenshot(name) {
            out[name] = (try? FileManager.default.attributesOfItem(atPath: dir.appending(path: name).path)[.size] as? Int) ?? -1
        }
        return out
    }
    var seen = Set(listing().keys)
    var pending: [String: (size: Int, app: String?)] = [:]
    let changes = DirWatcher(dir)
    print("watching \(dir.path) for screenshots")
    var checked = Date()
    while true {
        await changes.next(timeout: pending.isEmpty ? .seconds(3) : .milliseconds(300))   // instant on change; 0.3 s while a file settles
        // Screenshots go somewhere else now (⌘⇧5 → Options, or System Settings): watch the new folder.
        if Date().timeIntervalSince(checked) > 5 {
            checked = Date()
            if screenshotFolder().standardizedFileURL != dir.standardizedFileURL {
                noAccess.remove(dir.path)   // not this folder's problem any more
                print("screenshots now go elsewhere"); return
            }
        }
        let now = listing()
        if regained { regained = false; seen = Set(now.keys); pending = [:]; continue }
        pending = pending.filter { now[$0.key] != nil }   // gone before it settled: stop waiting for it (else: polling forever)
        for (name, size) in now.sorted(by: { $0.key < $1.key }) where !seen.contains(name) {   // in the order you took them
            guard let p = pending[name], p.size == size else {
                // First sight: the app in front is the one being captured (not the screenshot tool itself).
                let front = ProcessInfo.processInfo.environment["NEATLY_FRONT_APP"]   // tests: don't depend on the screen
                    ?? NSWorkspace.shared.frontmostApplication?.localizedName
                let app = ["screencaptureui", "Screenshot", "neatly", "loginwindow"].contains(front ?? "") ? nil : front
                pending[name] = (size, pending[name]?.app ?? app)
                continue
            }
            seen.insert(name); pending[name] = nil
            if paused || neatly.profile.watchScreenshots == false { continue }
            let url = dir.appending(path: name)
            await Warm.ready()
            // explicit: a screenshot's name is never "already meaningful" ("Bildschirmfoto 2026-…" in German too).
            guard case .suggested(let s) = await neatly.suggest(for: url, explicit: true, app: p.app, within: .seconds(20)),
                  let renamed = try? Rename.apply(url, to: s.name) else { print("\(name)  screenshot: no better name"); continue }
            seen.insert(renamed.lastPathComponent)
            print("\(name)  →  \(renamed.lastPathComponent)   [screenshot, \(s.via)]")
            if neatly.profile.copyScreenshots == true, let img = NSImage(contentsOf: renamed) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([img])
            }
            // The pill runs on its own: the next screenshot is named (and copied) right away, its pill shown under
            // this one, instead of waiting until this pill is gone.
            Task { @MainActor in await screenshotPill(name: name, url: url, renamed: renamed, s, app: p.app) }
        }
        seen.formUnion(ShotNames.given); ShotNames.given.removeAll()
        seen.formIntersection(now.keys)
    }
}

/// Names a screenshot's pill gave back (Undo restores "Screenshot …"): the watcher must not name them again.
@MainActor enum ShotNames { static var given = Set<String>() }

/// The pill for one named screenshot: keep, change the name, ask for another one (up to 3 times), or undo.
@MainActor func screenshotPill(name: String, url: URL, renamed: URL, _ s: Suggestion, app: String?) async {
    working += 1; defer { working -= 1 }
    var file = renamed, shown = s.name, rejected: [String] = []
    var chosen: String? = s.name, byYou = false
    pill: while true {
        let reply = await InApp.pill(name: shown, file: file, seconds: max(timeout, 4))
        switch reply {
        case "undo":
            if let back = try? Rename.undo(file, all: true) { Decision.markKeep(back); ShotNames.given.insert(back.lastPathComponent) }
            chosen = nil; byYou = true
            print("   undone")
            break pill
        case "redo" where rejected.count < 3:
            rejected.append(shown)
            var alt = neatly; alt.avoid = rejected
            guard case .suggested(let s2) = await alt.suggest(for: file, explicit: true, app: app),
                  let moved = try? Rename.apply(file, to: s2.name) else { print("   no other name found"); byYou = true; break pill }
            ShotNames.given.insert(moved.lastPathComponent)
            file = moved; shown = s2.name; chosen = s2.name
            print("   another name: \(moved.lastPathComponent)")
        case let r where r.hasPrefix("rename\t"):
            let typed = String(r.dropFirst(7))
            if let moved = try? Rename.apply(file, to: typed) { ShotNames.given.insert(moved.lastPathComponent); file = moved }
            Decision.markKeep(file)
            chosen = typed; byYou = true
            print("   you named it: \(file.lastPathComponent)")
            break pill
        default:
            if !rejected.isEmpty { byYou = true }   // you asked for another name and kept it
            break pill
        }
    }
    if chosen != nil { History.add(HistoryEntry(kind: .screenshot, from: url, to: file, auto: !byYou)) }
    let ev = s.evidence
    // Your edits (and undos) teach future names; a pill that just timed out doesn't.
    var c = Correction(original: name, suggested: s.name, chosen: chosen ?? "", via: s.via, source: nil, title: ev.headline,
                       auto: byYou ? nil : true, context: String(gist(ev).prefix(300)), shot: true)
    c.stem = s.stem; c.tag = s.tag
    c.save()
}

// Watch mode: poll once a second; a file is "done" when its size stops changing.
/// Folders neatly isn't allowed to read (shown in the neatly window with a button to Settings).
var noAccess = Set<String>()

/// Menu bar → Pause: new files are noticed but left alone until you resume.
var paused = false

/// Files being handled right now (a download being looked at or moved, a screenshot's pill): an update waits
/// for these before it restarts neatly.
var working = 0

/// Slow file work (reading a big PDF, comparing two large files byte by byte, scanning your folders) runs
/// off the main thread, so the menu-bar icon, popups and pills never freeze while it happens.
func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated) { work() }.value
}

/// Files that came into Downloads after `since` (the last heartbeat of the copy before) and before this copy
/// started: missed while neatly was closed. At most the last 7 days and the 50 newest; not installers, not files
/// neatly already handled or you named.
func missedDownloads(in dir: URL, among names: Set<String>, since: Date, skipping installers: Set<String>) -> [String] {
    let start = Date(), cutoff = max(since, start.addingTimeInterval(-7 * 86_400))
    var found: [(String, Date)] = []
    for name in names where !installers.contains((name as NSString).pathExtension.lowercased()) {
        let u = dir.appending(path: name)
        guard !Decision.hasKeepMark(u),
              let v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey]),
              let added = v.addedToDirectoryDate ?? v.creationDate, added > cutoff, added <= start else { continue }
        found.append((name, added))
    }
    return found.sorted { $0.1 > $1.1 }.prefix(50).map(\.0).sorted()
}

@MainActor func watchDownloads() async {
    await Welcome.wait()   // first start: not before the welcome window explained the folder prompts
    let dir = URL(fileURLWithPath: ((args.first ?? "~/Downloads") as NSString).expandingTildeInPath)
    let skip: Set<String> = ["crdownload", "download", "part", "partial"]
    let installers: Set<String> = ["dmg", "pkg", "app", "iso"]   // nothing to file
    // No permission (you clicked "Don't Allow"): say so, and keep checking — it starts working once allowed.
    // Then the files already there are old ones, not new downloads.
    var blind = false, regained = false
    func listing() -> [String: Int] {
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                                                options: [.skipsHiddenFiles])
            if blind { blind = false; regained = true }
            if noAccess.contains(dir.path) { noAccess.remove(dir.path); print("access to \(dir.path) is back") }
        } catch {
            blind = true
            if !noAccess.contains(dir.path) {
                noAccess.insert(dir.path)
                print("neatly can't see \(dir.path): no permission. Allow it in System Settings → Privacy & Security → Files and Folders → neatly.")
            }
            return [:]
        }
        let names = Set(items.map(\.lastPathComponent))
        var out: [String: Int] = [:]
        for u in items where !skip.contains(u.pathExtension.lowercased())
            && !(screenshots && isScreenshot(u.lastPathComponent) && dir.standardizedFileURL == screenshotFolder().standardizedFileURL)
            && (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {   // files only
            let size = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            // Not real yet: an empty placeholder (Firefox), or the browser is still writing next to it.
            if size == 0 || skip.contains(where: { names.contains(u.lastPathComponent + "." + $0) }) { continue }
            out[u.lastPathComponent] = size
        }
        return out
    }
    var seen = Set(listing().keys)
    var pending: [String: Int] = [:]
    var sizeSince: [String: Date] = [:]
    // The files neatly already knows, by name → file number. A known file under a new name was renamed by you
    // (in Finder, or by another app): that isn't a new download, and your name stays.
    func fileNumber(_ name: String) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: dir.appending(path: name).path)[.systemFileNumber] as? NSNumber)?.uint64Value
    }
    var numbers: [String: UInt64] = [:]
    for n in seen { numbers[n] = fileNumber(n) }
    // Downloads that arrived while neatly was closed (after the last copy's heartbeat): one popup for them.
    // One file gets the usual popup. Either way, no answer = nothing changes.
    var missedOne: String?
    if ask, !paused, neatly.profile.watchDownloads != false, let last = Lifecycle.previous?.at {
        let missed = missedDownloads(in: dir, among: seen, since: last, skipping: installers)
        if missed.count == 1 { missedOne = missed[0]; seen.remove(missed[0]); print("\(missed[0])  arrived while neatly was closed") }
        if missed.count >= 2 {
            working += 1
            await handleBatch(missed.map { dir.appending(path: $0) }, downloads: dir, missed: true)
            working -= 1
            let current = listing()
            seen.formIntersection(current.keys)
            seen.formUnion(current.keys.filter { Decision.hasKeepMark(dir.appending(path: $0)) })
            numbers = [:]; for n in seen { numbers[n] = fileNumber(n) }
            Lifecycle.beat()
        }
    }
    let changes = DirWatcher(dir)
    var warmed = Date.distantPast
    if neatly.useModel { Warm.start() }   // fresh install: everything set up before the first download
    if screenshots { Task { while true { await watchScreenshots(screenshotFolder()) } } }   // follows the folder if it changes
    print("watching \(dir.path) — download something (Ctrl-C to stop)")
    while true {
        await changes.next(timeout: pending.isEmpty ? .seconds(3) : .milliseconds(150))
        // A download in progress: load the model now, so it's ready when the file lands.
        // (Only for a download that's moving: one abandoned days ago doesn't keep the model loaded forever.)
        if neatly.useModel, Date().timeIntervalSince(warmed) > 120,
           ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .contains(where: { skip.contains($0.pathExtension.lowercased()) && Date().timeIntervalSince(
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) < 600 }) {
            warmed = Date(); Task.detached { Neatly.prewarm() }
        }
        var now = listing()
        if regained {
            regained = false; seen = Set(now.keys); pending = [:]; sizeSince = [:]
            numbers = [:]; for n in seen { numbers[n] = fileNumber(n) }
            continue
        }
        var ready: [String] = []
        // Gone before it settled (a temporary file, renamed or deleted within seconds): stop waiting for it, or the
        // watcher keeps polling every 0.15 s forever.
        pending = pending.filter { now[$0.key] != nil }
        sizeSince = sizeSince.filter { now[$0.key] != nil }
        // Renamed by you: a file neatly knew, now under a new name.
        let gone = Dictionary(numbers.filter { now[$0.key] == nil }.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        if !gone.isEmpty {
            for name in now.keys where !seen.contains(name) {
                guard let n = fileNumber(name), let was = gone[n] else { continue }
                seen.insert(name); pending[name] = nil; sizeSince[name] = nil
                Decision.markKeep(dir.appending(path: name))
                print("\(name)  renamed by you (was \(was)) — left as is")
            }
        }
        for (name, size) in now where !seen.contains(name) {
            // Finished = same size for 0.6 s (a download that pauses briefly isn't mistaken for a finished one).
            // Browsers download under a temporary name and stamp the finished file with where it came from:
            // with that stamp, one unchanged check is enough.
            let fromBrowser = getxattr(dir.appending(path: name).path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0) > 0
            // Anything else (curl, an agent, a copy from a slow disk) may pause mid-write: wait for 3 s of stillness.
            if pending[name] == size, Date().timeIntervalSince(sizeSince[name] ?? Date()) >= (fromBrowser ? 0.1 : 3) {
                ready.append(name)
            } else if pending[name] != size { pending[name] = size; sizeSince[name] = Date() }
        }
        if !ready.isEmpty { working += 1 }
        let handling = !ready.isEmpty
        // Several at once ("Download all", a few attachments): gather the rest of the group, then one popup for all.
        if ask, !ready.isEmpty, !paused, neatly.profile.watchDownloads != false {
            let group = await gatherGroup(ready, in: dir, seen: seen, listing: listing, downloading: {
                Set(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
                    skip.contains(($0 as NSString).pathExtension.lowercased()) })
            })
            let files = group.filter { !installers.contains(($0 as NSString).pathExtension.lowercased()) }
            if files.count >= 3 {
                for name in group { seen.insert(name); pending[name] = nil; sizeSince[name] = nil }
                await handleBatch(files.sorted().map { dir.appending(path: $0) }, downloads: dir)
                ready = group.filter { !files.contains($0) }   // installers: as usual (nothing to file)
                now = listing()
                seen.formUnion(now.keys.filter { Decision.hasKeepMark(dir.appending(path: $0)) })
            } else {
                ready = group
            }
        }
        for name in ready.sorted() {
            do {
                seen.insert(name); pending[name] = nil; sizeSince[name] = nil
                if paused || neatly.profile.watchDownloads == false { print("\(name)  skip (paused)"); continue }
                let url = dir.appending(path: name)
                // What the file is now. Before renaming, moving or trashing it, neatly checks it's still exactly this:
                // if it grew, or was replaced, while you were deciding, it's looked at again from the start.
                let stamp = FileStamp(url)
                let original = url.deletingPathExtension().lastPathComponent
                // Every new download gets a name and a folder idea — except installers and files already handled.
                var nameIdea = original, via = "kept", evidence: Evidence, canonical = "", tag: String?
                await Warm.ready()
                switch await neatly.suggest(for: url, explicit: force, within: .seconds(20)) {
                case .suggested(let s):
                    nameIdea = s.name; via = s.via; evidence = s.evidence; canonical = s.stem; tag = s.tag
                    print("\(name)  →  \(s.name)   [\(s.via), \(Int(s.millis.rounded())) ms]")
                case .kept(let r) where r != "name already meaningful":
                    print("\(name)  skip (\(r))"); continue
                case .kept, .unsure:
                    evidence = await offMain { Destination.keptEvidence(url).0 }
                    // The name looks fine, but rules may know a more specific one (Sample-MT → cs331-midterm1-fall19-solutions).
                    // Only rules: a model guess shouldn't replace a name a person may have chosen.
                    var rulesOnly = neatly; rulesOnly.useModel = false
                    if case .suggested(let s) = await rulesOnly.suggest(for: url, explicit: true), s.via.hasPrefix("rules") {
                        nameIdea = s.name; via = s.via; evidence = s.evidence; canonical = s.stem
                        print("\(name)  name ok, but rules suggest \(s.name)")
                    } else {
                        print("\(name)  name ok")
                    }
                }
                guard ask else {
                    if apply, nameIdea != original { _ = try? Rename.apply(url, to: nameIdea) }
                    continue
                }
                if installers.contains(url.pathExtension.lowercased()) { continue }
                // Folder ideas start from neatly's own name, before your style: "2026-11-30 CS331 Midterm" would hide
                // the course code behind the date.
                let kebab = nameIdea == original ? await offMain({ Destination.keptEvidence(url).1 })
                    : !canonical.isEmpty ? canonical
                    : nameIdea.lowercased().split(whereSeparator: { "-_ ".contains($0) }).joined(separator: "-")
                // "Always do this": one of your rules says where files from this site go.
                let host = evidence.sourceHost
                let rule = Habits.rule(for: host, in: neatly.profile.rules ?? [:]).map { URL(fileURLWithPath: $0) }
                    .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                let target: URL?
                if let rule { target = rule } else {
                    let folders = await offMain { Destination.cachedIndex() }
                    target = await Destination.best(name: kebab, evidence: evidence, folders: folders,
                                                    useModel: neatly.useModel)
                }
                print("   folder: \(Destination.short(target))\(rule != nil ? " (your rule)" : "")")
                // Match the neighbours: in a folder of "Lab Report - JKL" files, a new one is styled the same way.
                if nameIdea != original, var local = await offMain({ Destination.style(of: target) }) {
                    local.length = neatly.profile.length; local.date = neatly.profile.date; local.appName = neatly.profile.appName
                    let styled = local.render(kebab, date: evidence.date, casing: StyleProfile.casing(
                        in: [evidence.metadataTitle, evidence.headline, evidence.bodySnippet].compactMap { $0 }))
                    if styled != nameIdea { print("   styled like its folder: \(styled)"); nameIdea = styled }
                }
                // Downloaded the same file twice? Say so in the popup (with a Move to Trash button) instead of
                // silently making a "-2" copy. Nobody answers → both are kept: neatly never deletes on its own.
                let twin = await offMain { Destination.duplicate(of: url, in: target) ?? Destination.duplicate(of: url, in: dir) }
                // The name is already good: it stays exactly as it is, so the popup only offers the folder.
                // No folder idea either (and no duplicate)? Then there's nothing to suggest: no popup at all.
                // (A stray space isn't a new name: "Fincart meeting " stays as it is.)
                let keepsName = nameIdea.trimmingCharacters(in: .whitespaces) == original.trimmingCharacters(in: .whitespaces)
                if keepsName { nameIdea = original }
                if keepsName && target == nil && twin == nil { print("   nothing to suggest — left as is"); continue }
                if keepsName { print("   popup: folder only (name kept)") }
                // You always answer files like this the same way (same site, same kind of file): neatly does that
                // without a popup, with Undo, and still asks now and then. Off in the neatly window: always ask.
                var plan = Habits.Plan.ask
                if !keepsName, twin == nil, neatly.profile.askLess != false {
                    let askAgain = neatly.profile.askAgain ?? [:], folderIdea = target != nil && rule == nil, file = name
                    plan = await offMain { Habits.plan(host: host, file: file, folderIdea: folderIdea, askAgain: askAgain) }
                }
                let quiet = plan != .ask
                let ev = evidence, suggestedName = nameIdea, how = via, context = String(gist(evidence).prefix(300))
                let stem = kebab, offeredTag = tag
                let log = { (chosen: String, folder: URL?, auto: Bool) in
                    var c = Correction(original: name, suggested: suggestedName, chosen: chosen, via: how,
                                       source: ev.sourceHost, title: ev.metadataTitle ?? ev.headline,
                                       suggestedFolder: target?.path, chosenFolder: folder?.path,
                                       auto: auto ? true : nil, context: context, quiet: quiet ? true : nil)
                    c.stem = stem; c.tag = offeredTag
                    c.save()
                }
                let answer: Answer
                switch plan {
                case .renameQuietly:
                    print("   no popup: you always kept neatly's name for \(Habits.label(Habits.situation(host: host, file: name)).lowercased())")
                    answer = .save(name: nameIdea, folder: target, auto: true)
                case .leaveQuietly:
                    print("   no popup: you always leave \(Habits.label(Habits.situation(host: host, file: name)).lowercased()) as they are")
                    answer = .keep
                case .ask:
                    let wasMissed = name == missedOne
                    if wasMissed { missedOne = nil }
                    answer = await askUser(file: name, suggestion: nameIdea, folder: target, path: url, duplicate: twin,
                                           pinned: rule != nil, moveOnly: keepsName, leave: wasMissed)
                }
                // Still the same file neatly looked at? (Not grown, not swapped for another one meanwhile.)
                if case .noAnswer = answer {} else if let stamp, FileStamp(url) != stamp {
                    if FileStamp(url) != nil {
                        print("   \(name) changed while you were deciding — looking at it again")
                        seen.remove(name)
                    } else { print("   \(name) is gone — nothing to do") }
                    continue
                }
                switch answer {
                case .save(let typed, var folder, let auto):
                    let chosen = keepsName ? original : typed   // folder only: the name stays (moving drops a stray space)
                    // Nobody looked: keep the new name, but leave it in Downloads — unless your rule says where it goes,
                    // or you always put files like this in the suggested folder (handled without a popup).
                    if auto && rule == nil && !quiet { folder = nil }
                    // Off the main thread: a big file going to another drive takes a while, and the menu, popups and
                    // pills must keep working meanwhile.
                    let into = folder
                    var done: URL? = url
                    if !(chosen == original && folder == nil) { done = await offMain { try? Rename.apply(url, to: chosen, in: into) } }
                    // Can't put it in that folder (no permission, drive gone, full)? Keep the name, leave it in Downloads, say so.
                    if done == nil, let f = folder, FileManager.default.fileExists(atPath: url.path) {
                        done = chosen == original ? url : (try? Rename.apply(url, to: chosen))
                        print("   couldn't put it in \(Destination.short(f)) (no permission, or the drive is gone) — kept in Downloads")
                        Notice.show("Couldn't save in \(shortFolder(f)) — kept in Downloads.", icon: "exclamationmark.triangle.fill")
                        folder = nil
                    }
                    if let done, done.deletingLastPathComponent() == dir { seen.insert(done.lastPathComponent) }
                    let edited = chosen != nameIdea || folder?.path != target?.path
                    log(chosen, folder, auto)                 // every answer teaches names and folders (auto ones don't)
                    if let done { Decision.markKeep(done) }   // handled: never ask again
                    guard let done else { print("   couldn't rename \(name) (locked, in use, or gone) — left as it was"); continue }
                    print("   saved as \(Destination.short(folder))/\(done.lastPathComponent)\(quiet ? " (without asking)" : auto ? " (no answer, auto-saved)" : edited ? " (your edit)" : "")")
                    guard done != url else { continue }
                    let entry = HistoryEntry(kind: .download, from: url, to: done, host: host, auto: auto)
                    History.add(entry)
                    // Saved while you were away: say so, with Undo, without holding up the next download.
                    if auto {
                        Pills.enqueue {
                            guard FileManager.default.fileExists(atPath: done.path) else { return }
                            let reply = await InApp.pill(name: done.deletingPathExtension().lastPathComponent, file: done,
                                                         seconds: max(timeout, 4), redo: false)
                            let id = entry.id
                            if reply == "undo", let back = await offMain({ try? History.revert(id) }) {
                                print("   undone: \(back.lastPathComponent)")
                            } else if reply.hasPrefix("rename\t"), let moved = try? Rename.apply(done, to: String(reply.dropFirst(7))) {
                                Decision.markKeep(moved)
                                History.add(HistoryEntry(kind: .download, from: done, to: moved, host: host))
                                // A new name after the fact: an edit, like one in the popup.
                                Correction(original: name, suggested: done.deletingPathExtension().lastPathComponent,
                                           chosen: moved.deletingPathExtension().lastPathComponent, via: "pill", source: host,
                                           title: ev.metadataTitle ?? ev.headline, context: context, later: true).save()
                                print("   you named it: \(moved.lastPathComponent)")
                            }
                        }
                    }
                case .trash:
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    print("   duplicate of \(twin?.lastPathComponent ?? "a file you have") — moved to Trash")
                case .keep:
                    Decision.markKeep(url); log("", nil, quiet)
                    print("   left as is")
                case .noAnswer: print("   no answer, left as is")
                }
            }
        }
        if handling { working -= 1; Lifecycle.beat() }   // handled: not "missed" at the next start
        // Forget deleted files. A fresh look: `now` is from before the popups, so it lacks the names given meanwhile,
        // and a renamed file would come back as a "new download" (and get swept into the next batch folder).
        let current = listing()
        seen.formIntersection(current.keys)
        if apply { seen.formUnion(current.keys) }
        numbers = numbers.filter { seen.contains($0.key) }
        for n in seen where numbers[n] == nil { numbers[n] = fileNumber(n) }
    }
}

if watch {
    // One process: the menu-bar icon, the Downloads watcher and the screenshot watcher, all on the main run loop.
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.delegate = AppDelegate.shared   // opening the app again → show its window
    installMainMenu(quit: #selector(MenuBar.quit), target: MenuBar.shared)   // ⌘V in name fields, ⌘W, ⌘Q (asks first)
    #if APPSTORE
    // No launchd service to write the log: send it to the app's own Logs folder (before anything prints).
    let logFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/neatly.log")
    try? FileManager.default.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !headless { freopen(logFile.path, "a", stdout); setvbuf(stdout, nil, _IOLBF, 0) }
    #endif
    Lifecycle.start(takeOver: takeOverArg)   // one copy at a time; the heartbeat for downloads missed while closed
    #if APPSTORE
    FolderAccess.ensure()
    FolderAccess.importOnce()   // allowed in an earlier version: what the website version knew comes over now
    // The alert above explained the one permission there is: no "macOS asks next" step in the neatly window.
    Welcome.finish()
    LoginItem.offerOnce()
    LoginItem.dropAgent(takingOver: takeOverArg)
    #endif
    if menuBar { MenuBar.shared.start() }
    Log.trim()
    #if !APPSTORE
    Updater.start()
    #endif
    Task { await watchDownloads() }
    // style.json changed by something else (`neatly style` in Terminal, an import): use it, don't overwrite it later.
    Task { @MainActor in
        while true {
            try? await Task.sleep(for: .seconds(5))
            let now = StyleProfile.modified()
            guard now != profileStamp else { continue }
            if now == nil { neatly.profile = .standard }
            else if let p = StyleProfile.load() { neatly.profile = p }
            else { profileStamp = now; continue }   // half-written or broken: keep what's in use
            applyProfile()
            print("settings changed outside neatly: reloaded")
        }
    }
    // What became of files neatly named (renamed, moved or undone by you since) teaches like an edit in the popup.
    Task.detached(priority: .utility) {
        try? await Task.sleep(for: .seconds(30))
        while true {
            for c in Feedback.sweep() {
                print("learned: \(c.suggested) → \(c.chosen.isEmpty ? "undone" : c.chosen)\(c.chosenFolder.map { " in \(Destination.short(URL(fileURLWithPath: $0)))" } ?? "")")
            }
            try? await Task.sleep(for: .seconds(1800))
        }
    }
    NSApp.run()
}

// Naming files from the command line.
@MainActor func runFiles() async {
    // Expand folders one level (Downloads, Desktop) — skip hidden and in-progress downloads.
    let partial: Set<String> = ["crdownload", "download", "part", "partial"]
    var files: [URL] = []
    for p in args {
        let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            print("not found: \(p)"); continue
        }
        if isDir.boolValue {
            let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                                       options: [.skipsHiddenFiles])) ?? []
            files += items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else { files.append(url) }
    }
    files.removeAll { partial.contains($0.pathExtension.lowercased()) }

    if neatly.useModel { print("model: \(Neatly.modelStatus)\n") }

    let pad = min(48, files.map(\.lastPathComponent.count).max() ?? 0)
    let folderIndex = whereTo ? Destination.cachedIndex() : []
    /// --where --why: the folders the model chose from, closest first.
    func showShortlist(_ name: String, _ e: Evidence) {
        guard why else { return }
        let t0 = Date()
        let list = Destination.shortlist(name: name, evidence: e, folders: folderIndex, k: 5)
        print("      closest: \(list.map { Destination.short($0.url) }.joined(separator: " | "))  (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
    }
    var renamed = 0, suggested = 0, kept = 0, unsure = 0
    for url in files {
        let old = url.lastPathComponent
        let shown = old.count > pad ? String(old.prefix(pad - 1)) + "…" : old.padding(toLength: pad, withPad: " ", startingAt: 0)
        switch await neatly.suggest(for: url, explicit: force) {
        case .kept(let r):
            kept += 1
            if why || whereTo { print("\(shown)     keep   (\(r))") }
            if whereTo {
                let (ev, kebab) = Destination.keptEvidence(url)
                let f = await Destination.best(name: kebab, evidence: ev, folders: folderIndex, useModel: neatly.useModel)
                print("      folder:  \(Destination.short(f))")
                showShortlist(kebab, ev)
            }
        case .unsure(let r):
            unsure += 1
            if why { print("\(shown)     ?      (\(r))") }
        case .suggested(let s):
            suggested += 1
            let new = url.pathExtension.isEmpty ? s.name : "\(s.name).\(url.pathExtension.lowercased())"
            print("\(shown)  →  \(new)   [\(s.via), \(Int(s.millis.rounded())) ms]")
            if whereTo {
                let f = await Destination.best(name: s.name, evidence: s.evidence, folders: folderIndex, useModel: neatly.useModel)
                print("      folder:  \(Destination.short(f))")
                showShortlist(s.name, s.evidence)
            }
            if why {
                let e = s.evidence
                if let h = e.sourceDescription { print("      source:  \(h)") }
                if let t = e.metadataTitle { print("      title:   \(t)") }
                if let h = e.headline { print("      heading: \(h)") }
                if !e.labels.isEmpty { print("      labels:  \(e.labels.joined(separator: ", "))") }
                if let p = e.paper { print("      paper:   \(p.title) (\(p.year.map(String.init) ?? "?"))") }
            }
            if apply {
                do { try Rename.apply(url, to: s.name); renamed += 1 }
                catch { print("      rename failed: \(error.localizedDescription)") }
            }
        }
    }
    print("\n\(files.count) file(s): \(suggested) suggested, \(kept) kept as is, \(unsure) unsure"
          + (apply ? " — \(renamed) renamed" : " — nothing changed (use --apply)"))
}
await runFiles()

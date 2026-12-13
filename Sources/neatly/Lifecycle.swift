import AppKit
import NeatlyCore

/// Staying on, and one copy at a time.
///
/// TestFlight builds 0.7.1 (10 and 11) ran as a launchd agent with "Open at login" on. launchd started that copy
/// again when it stopped without being quit (an update or a crash); Quit from the menu exits normally. App Review
/// turned the agent down (it lands in "Allow in the Background", which asks for an administrator's password), so
/// the App Store version is a plain login item again and LoginItem.dropAgent removes the agent. Until then, a copy
/// started by launchd takes over from one opened by hand, and a copy opened with --take-over takes over from it.
///
/// The heartbeat file says which copy runs and when it last did. At the next start, downloads that arrived after
/// it were missed while neatly was closed: they are offered in one popup (see watchDownloads).
@MainActor
enum Lifecycle {
    /// The agent's launchd label. Tests use their own.
    static let agentLabel = ProcessInfo.processInfo.environment["NEATLY_AGENT_LABEL"] ?? "dev.neatly.app.agent"
    /// Started by launchd as that agent. (Windows and popups it starts inherit the variable, but not parent 1.)
    static let underAgent = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == agentLabel && getppid() == 1
    /// You quit (menu, ⌘Q, Uninstall), or another copy took over: exit normally, so launchd doesn't start it again.
    static var quitByUser = false
    /// Quitting because you log out, restart or shut down.
    static var systemQuit = false
    /// Run once this copy has finished handing over (turning "Open at login" off: unregister the agent).
    static var onLeave: (() -> Void)?
    /// Unsuccessful exit (75) = launchd starts neatly again. Only for the agent, and only when nobody chose to quit.
    static var exitCode: Int32 { underAgent && !quitByUser && !systemQuit ? 75 : 0 }

    // MARK: Heartbeat

    struct Alive { let pid: Int32; let at: Date }
    static var aliveURL: URL { Correction.fileURL.deletingLastPathComponent().appending(path: "alive") }
    static var showWindowURL: URL { Correction.fileURL.deletingLastPathComponent().appending(path: "show-window") }
    /// The heartbeat left by the copy before this one (read at start, before this copy writes its own).
    static private(set) var previous: Alive?

    static func readAlive() -> Alive? {
        guard let s = try? String(contentsOf: aliveURL, encoding: .utf8) else { return nil }
        let p = s.split(whereSeparator: \.isWhitespace)
        guard p.count == 2, let pid = Int32(p[0]), let t = Double(p[1]) else { return nil }
        return Alive(pid: pid, at: Date(timeIntervalSince1970: t))
    }

    static func beat() {
        try? FileManager.default.createDirectory(at: aliveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "\(getpid()) \(Date().timeIntervalSince1970)".write(to: aliveURL, atomically: true, encoding: .utf8)
    }

    /// Still running? EPERM means it exists but the sandbox won't let us signal it.
    static func running(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// That process is a neatly (same app, or same program for a copy outside an app), not another program that
    /// got the same number after a restart.
    static func isNeatly(_ pid: Int32) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if let id = Bundle.main.bundleIdentifier { return app.bundleIdentifier == id }
        guard let theirs = app.executableURL, let mine = Bundle.main.executableURL else { return false }
        return theirs.resolvingSymlinksInPath().path == mine.resolvingSymlinksInPath().path
    }

    /// When the Mac last started: a heartbeat from before it is from another session.
    static var bootTime: Date {
        var tv = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1e6)
    }

    // MARK: One copy

    static var note: Notification.Name {
        Notification.Name("dev.neatly.takeover" + (ProcessInfo.processInfo.environment["NEATLY_NOTIFY"] ?? ""))
    }

    /// At start, before anything else of the watcher. `takeOver`: asked to take over (turning "Open at login" off
    /// starts a new copy that way). A copy started by launchd always takes over. Any other copy runs as before.
    static func start(takeOver: Bool) {
        previous = readAlive()
        if let p = previous, underAgent || takeOver, p.pid != getpid(), Date().timeIntervalSince(p.at) < 180, p.at > bootTime,
           running(p.pid), isNeatly(p.pid) {
            print("another neatly is running (pid \(p.pid)): taking over")
            // The pid goes as the object: a sandboxed app may not send a userInfo dictionary.
            let begin = Date()
            var asked = Date.distantPast
            while running(p.pid) && Date().timeIntervalSince(begin) < 600 {
                if Date().timeIntervalSince(asked) > 3 {   // again every 3 s: it may still be starting up
                    DistributedNotificationCenter.default().postNotificationName(note, object: String(p.pid), userInfo: nil,
                                                                                 deliverImmediately: true)
                    asked = Date()
                }
                usleep(200_000)
            }
            print(running(p.pid) ? "pid \(p.pid) didn't stop: running anyway" : "took over from pid \(p.pid)")
        }
        beat()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { beat() } }
        DistributedNotificationCenter.default().addObserver(forName: note, object: String(getpid()), queue: .main) { _ in
            MainActor.assumeIsolated { handOver() }
        }
    }

    /// The window was open in the copy that just handed over: open it here.
    static func showWindowIfHandedOver() {
        guard FileManager.default.fileExists(atPath: showWindowURL.path) else { return }
        try? FileManager.default.removeItem(at: showWindowURL)
        if !headless { HomeWindow.shared.show() }
        print("app: window reopened after the hand-over")
    }

    private static var leaving = false

    /// Another copy takes over: finish what's open (a popup, a file being moved), then quit normally.
    static func handOver() {
        guard !leaving else { return }
        leaving = true
        print("another copy is taking over: quitting when idle")
        Task { @MainActor in
            let begin = Date()
            while (working > 0 || InApp.busy) && Date().timeIntervalSince(begin) < 300 {
                try? await Task.sleep(for: .milliseconds(300))
            }
            if HomeWindow.shared.window?.isVisible == true { FileManager.default.createFile(atPath: showWindowURL.path, contents: nil) }
            quitByUser = true
            onLeave?()
            NSApp.terminate(nil)
        }
    }

    // MARK: Quitting

    /// From AppDelegate.applicationShouldTerminate: a quit sent because you log out, restart or shut down.
    static func noteQuitEvent() {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventClass == AEEventClass(kCoreEventClass),
              e.eventID == AEEventID(kAEQuitApplication),
              let why = e.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return }
        let system: [OSType] = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
        if system.contains(why) { systemQuit = true }
    }

    /// From AppDelegate.applicationWillTerminate.
    static func willTerminate() {
        beat()
        let code = exitCode
        if code != 0 {
            print("stopped from outside (an update?): launchd starts neatly again")
            exit(code)
        }
    }
}

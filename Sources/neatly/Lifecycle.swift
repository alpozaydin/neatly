import Foundation
import NeatlyCore

/// When neatly last ran, for downloads missed while it was closed.
///
/// The heartbeat file says which copy runs and when it last did (every minute, after each handled download, and at
/// quit). At the next start, downloads that arrived after it were missed while neatly was closed: they are offered
/// in one popup (see watchDownloads).
@MainActor
enum Lifecycle {
    struct Alive { let pid: Int32; let at: Date }
    static var aliveURL: URL { Correction.fileURL.deletingLastPathComponent().appending(path: "alive") }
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

    /// At start, before anything else of the watcher.
    static func start() {
        previous = readAlive()
        beat()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { beat() } }
    }

    /// From AppDelegate.applicationWillTerminate: downloads from now on were missed.
    static func willTerminate() { beat() }
}

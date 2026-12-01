// The App Store version is updated by the Mac App Store only: none of this is in it.
#if !APPSTORE
import Foundation
import CryptoKit
import NeatlyCore

/// Keeps neatly up to date by itself: on from the start, can be turned off in the window (More options).
/// Every few hours, when online: ask GitHub for the latest release; if it's newer, download it, check its SHA-256
/// against the published one and its signature against neatly's own key, make sure the new program actually runs,
/// update neatly.app in place, and restart. Any failure (offline, bad download, mismatch, no signature) changes
/// nothing; it simply tries again later.
enum Updater {
    /// NEATLY_UPDATE_URL / NEATLY_VERSION_OVERRIDE: tests point this at a local fake release.
    static var feed: URL {
        URL(string: ProcessInfo.processInfo.environment["NEATLY_UPDATE_URL"]
            ?? "https://api.github.com/repos/alpozaydin/neatly/releases/latest")!
    }
    static var current: String { ProcessInfo.processInfo.environment["NEATLY_VERSION_OVERRIDE"] ?? version }

    struct Release { let version: String; let archive: URL; let checksum: URL; let signature: URL? }

    /// Who may publish an update: the public halves of neatly's update keys. The private halves stay on the
    /// maintainer's Mac (scripts/sign-update.swift), so someone who could publish a GitHub release still can't
    /// make one that installs. The second key is a spare, kept offline, in case the first is lost.
    static let publishers = ["X7QDh/MyruWSPr7iFPNFrCM597w86hw3Xz7zT2sDZUU=", "ATfs69gIvO80p3h7Y7+bd9jzsSrSn1Bnl4s69s8XZTE="]

    static var trusted: [Curve25519.Signing.PublicKey] {
        var keys = publishers
        // Tests sign their fake release with a key of their own (only together with a fake feed).
        let env = ProcessInfo.processInfo.environment
        if env["NEATLY_UPDATE_URL"] != nil, let k = env["NEATLY_UPDATE_PUBKEY"] { keys = [k] }
        return keys.compactMap { Data(base64Encoded: $0).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } }
    }

    /// What is signed: the version and the download's SHA-256 (same as scripts/sign-update.swift).
    static func message(version: String, sha256 hex: String) -> Data { Data("neatly update \(version)\n\(hex)\n".utf8) }

    static func signed(_ signature: Data, version: String, sha256 hex: String) -> Bool {
        let m = message(version: version, sha256: hex)
        return trusted.contains { $0.isValidSignature(signature, for: m) }
    }

    /// "0.3.10" > "0.3.9"
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static func latest() async -> Release? {
        var req = URLRequest(url: feed, timeoutInterval: 20)
        req.setValue("neatly-updater", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        func asset(_ name: String) -> URL? {
            assets.first { ($0["name"] as? String) == name }.flatMap { ($0["browser_download_url"] as? String).flatMap(URL.init) }
        }
        guard let archive = asset("neatly-macos-arm64.tar.gz"), let sum = asset("neatly-macos-arm64.tar.gz.sha256") else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, archive: archive, checksum: sum,
                       signature: asset("neatly-macos-arm64.tar.gz.sig"))
    }

    enum Failure: Error { case download, checksum, signature, unpack, wontRun }

    /// Download, verify and install `r` into neatly.app. Returns the path of the updated app's program.
    static func install(_ r: Release) async throws -> URL {
        let work = FileManager.default.temporaryDirectory.appending(path: "neatly-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        guard let (tmp, _) = try? await URLSession.shared.download(from: r.archive),
              let (sumData, _) = try? await URLSession.shared.data(from: r.checksum) else { throw Failure.download }
        let tarball = work.appending(path: "neatly.tar.gz")
        try FileManager.default.moveItem(at: tmp, to: tarball)

        // The fingerprint must match the one published with the release, or nothing is touched.
        let expected = String(decoding: sumData, as: UTF8.self).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let actual = SHA256.hash(data: try Data(contentsOf: tarball)).map { String(format: "%02x", $0) }.joined()
        guard !expected.isEmpty, expected.lowercased() == actual else { throw Failure.checksum }
        // And signed by neatly's maintainer: no signature, or a wrong one, and nothing is touched.
        guard let sigURL = r.signature, let (sigData, _) = try? await URLSession.shared.data(from: sigURL),
              let sig = Data(base64Encoded: String(decoding: sigData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              signed(sig, version: r.version, sha256: actual) else { throw Failure.signature }

        guard AppBundle.run("/usr/bin/tar", ["-xzf", tarball.path, "-C", work.path]) == 0 else { throw Failure.unpack }
        let program = work.appending(path: "neatly")
        // The new program must run and say it's the version we expect — before anything is replaced.
        let p = Process(); let out = Pipe()
        p.executableURL = program; p.arguments = ["--version"]; p.standardOutput = out
        guard (try? p.run()) != nil else { throw Failure.wontRun }
        p.waitUntilExit()
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard p.terminationStatus == 0, said.contains(r.version) else { throw Failure.wontRun }

        // Keep the version that works now, so a broken update can be undone by itself (see checkHealth).
        try? FileManager.default.createDirectory(at: previousDir, withIntermediateDirectories: true)
        let backup = previousDir.appending(path: "neatly")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.copyItem(at: selfExecutable, to: backup)
        try Data(current.utf8).write(to: previousDir.appending(path: "version"))
        let app = try AppBundle.build(from: program, version: r.version)   // in place: Launchpad keeps it
        try? JSONEncoder().encode(Pending(to: r.version, from: current, starts: 0)).write(to: pendingURL)
        return app
    }

    // MARK: Rolling back a broken update

    static var dataDir: URL { Correction.fileURL.deletingLastPathComponent() }
    static var previousDir: URL { dataDir.appending(path: "previous") }
    static var pendingURL: URL { dataDir.appending(path: "update-pending.json") }
    static var skipURL: URL { dataDir.appending(path: "update-skip") }
    struct Pending: Codable { var to: String; var from: String; var starts: Int }

    /// Run at every start of the service. Just updated? Count the starts: a version that keeps crashing
    /// (launchd restarts it each time) is replaced by the previous one after 3 tries, and never installed again.
    /// One that runs fine for 2 minutes is kept.
    @MainActor static func checkHealth() {
        guard var p = (try? Data(contentsOf: pendingURL)).flatMap({ try? JSONDecoder().decode(Pending.self, from: $0) }) else { return }
        guard p.to == current else { try? FileManager.default.removeItem(at: pendingURL); return }
        p.starts += 1
        try? JSONEncoder().encode(p).write(to: pendingURL)
        if p.starts > 3 {
            let backup = previousDir.appending(path: "neatly")
            print("neatly \(p.to) keeps stopping — going back to \(p.from)")
            try? Data(p.to.utf8).write(to: skipURL)
            try? FileManager.default.removeItem(at: pendingURL)
            if FileManager.default.fileExists(atPath: backup.path), (try? AppBundle.build(from: backup, version: p.from)) != nil {
                if ProcessInfo.processInfo.environment["NEATLY_APP_DIR"] == nil { exit(0) }   // launchd starts the old one
            }
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ProcessInfo.processInfo.environment["NEATLY_UPDATE_SOON"] != nil ? 3 : 120))
            try? FileManager.default.removeItem(at: pendingURL)
            print("neatly \(current) is running fine")
        }
    }

    /// One check: returns the new version if neatly was updated.
    static func checkOnce() async -> String? {
        guard let r = await latest(), isNewer(r.version, than: current) else { return nil }
        // A version that had to be rolled back is skipped; the next one is tried again.
        if let bad = try? String(contentsOf: skipURL, encoding: .utf8), bad == r.version { return nil }
        do {
            _ = try await install(r)
            return r.version
        } catch {
            print("update to \(r.version) skipped: \(error) — will try again later")
            return nil
        }
    }

    /// In the background service: check a little after start, then every 6 hours, unless it's turned off.
    /// Tests (NEATLY_HEADLESS) never ask the real GitHub or touch the real app: only a fake release they set up.
    @MainActor static func start() {
        // (checkHealth ran first thing at startup, in main.swift.)
        if headless && ProcessInfo.processInfo.environment["NEATLY_UPDATE_URL"] == nil { return }
        // Only the copy inside neatly.app updates itself: `neatly --watch` run from Terminal or Homebrew's own
        // program must not build or replace an app in Applications, or restart under you.
        guard AppBundle.runningBundle != nil || ProcessInfo.processInfo.environment["NEATLY_UPDATE_URL"] != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ProcessInfo.processInfo.environment["NEATLY_UPDATE_SOON"] != nil ? 2 : 120))
            while true {
                if neatly.profile.autoUpdate != false, let v = await checkOnce() {
                    print("updated to neatly \(v)")
                    try? Data(v.utf8).write(to: Correction.fileURL.deletingLastPathComponent().appending(path: ".updated"))
                    // Restart into the new version once nothing is on screen and no file is half handled (launchd
                    // starts it again right away). Paused: not until you resume, or it would come back unpaused.
                    while InApp.busy || working > 0 || paused {
                        try? await Task.sleep(for: .seconds(5))
                    }
                    if ProcessInfo.processInfo.environment["NEATLY_APP_DIR"] == nil { exit(0) }
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }
}
#endif

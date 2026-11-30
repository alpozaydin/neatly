import Foundation

/// Every time you change a suggestion, we keep (what we saw, what we suggested, what you chose).
/// This is the data the "learn my style" features use. One JSON object per line, readable, deletable.
public struct Correction: Codable, Sendable {
    public var date = Date()
    public var original: String     // filename before
    public var suggested: String    // what neatly proposed
    public var chosen: String       // what you typed ("" = you kept the original name)
    public var via: String
    public var source: String?
    public var title: String?
    public var suggestedFolder: String?   // where neatly proposed to put it (nil = Downloads)
    public var chosenFolder: String?      // where you actually put it
    public var auto: Bool?                // saved by the countdown, not by you: not a signal of what you want
    public var context: String?           // one line on what the file was about, for finding similar files later
    /// Told afterwards, not in a popup: you renamed or moved the file neatly named, or undid it. `suggested` is the
    /// name the file had, `chosen` what you changed it to ("" = undone).
    public var later: Bool?
    public var quiet: Bool?               // handled without asking (you always said the same for files like it)
    public var shot: Bool?                // a screenshot (the pill), not a download
    public var stem: String?              // neatly's name before your style ("invoice-turkcell-nov26")
    public var tag: String?               // words neatly put in front because you just kept adding them ("expo-07")

    public init(original: String, suggested: String, chosen: String, via: String, source: String?, title: String?,
                suggestedFolder: String? = nil, chosenFolder: String? = nil, auto: Bool? = nil, context: String? = nil,
                later: Bool? = nil, quiet: Bool? = nil, shot: Bool? = nil) {
        self.original = original; self.suggested = suggested; self.chosen = chosen
        self.via = via; self.source = source; self.title = title
        self.suggestedFolder = suggestedFolder; self.chosenFolder = chosenFolder
        self.auto = auto; self.context = context
        self.later = later; self.quiet = quiet; self.shot = shot
    }

    /// What the file was about. Older entries have no context: fall back to the title and neatly's guess.
    var about: String {
        context ?? [title, suggested.replacingOccurrences(of: "-", with: " "), source.map { "from \($0)" }]
            .compactMap { $0 }.joined(separator: ". ")
    }

    /// "invoice" for "Invoice Turkcell Nov 2026", "invoice_turkcell_nov26" or "2026-11-30 Invoice Turkcell": the
    /// first word of what neatly suggested, in any style (a date in front isn't a word).
    var suggestedFirstWord: String {
        if let stem, let w = stem.split(separator: "-").first { return String(w) }
        return Style.tokens(suggested).first { $0.contains(where: \.isLetter) } ?? suggested
    }

    public static var fileURL: URL {
        StyleProfile.fileURL.deletingLastPathComponent().appending(path: "corrections.jsonl")
    }

    /// Kept small: only the most recent answers matter for learning.
    static let keep = 2000

    public func save() {
        var entry = self
        if auto == true { entry.context = nil }   // nobody looked: nothing to learn, so don't keep what the file said
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(entry) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
        trim(url, lines: Self.keep)
    }

    public static func all() -> [Correction] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? dec.decode(Correction.self, from: Data($0.utf8)) }
    }
}

/// Keep only the last `lines` lines of a log-like file (checked cheaply: only when it's grown past ~1.5× that).
public func trim(_ url: URL, lines: Int) {
    guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int), size > lines * 300,
          let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    let all = text.split(separator: "\n", omittingEmptySubsequences: true)
    guard all.count > lines * 3 / 2 else { return }
    try? (all.suffix(lines).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
}

/// What neatly did, for the History window: every rename and move, newest last, so any of them can be reverted.
public struct HistoryEntry: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case download, screenshot, tidy }
    public var id = UUID()
    public var date = Date()
    public var kind: Kind
    public var from: String          // full path before
    public var to: String            // full path after
    public var host: String?         // where a download came from (for "Always do this")
    public var auto: Bool?           // done by the countdown, not by you
    public var reverted: Bool?
    /// Which file it was (its file number), so Revert never touches a different file that took its name later,
    /// and still finds it after you renamed or moved it on the same disk. Older entries have none.
    public var file: UInt64?

    public init(kind: Kind, from: URL, to: URL, host: String? = nil, auto: Bool = false) {
        self.kind = kind; self.from = from.path; self.to = to.path; self.host = host; self.auto = auto ? true : nil
        file = Rename.lasting(to) ? Rename.number(to) : nil   // on a FAT or exFAT drive: found by name, as before
    }

    /// Where the file is now: where neatly left it, or wherever it went since on that disk. nil = gone, or the
    /// name now belongs to another file.
    public var current: URL? {
        let there = URL(fileURLWithPath: to)
        guard let file else { return FileManager.default.fileExists(atPath: to) ? there : nil }
        if Rename.number(there) == file { return there }
        // Renamed or moved since (Finder, the pill, another app): ask the disk where that file is now.
        var fs = statfs()
        let folder = there.deletingLastPathComponent().path
        guard statfs(FileManager.default.fileExists(atPath: folder) ? folder : (from as NSString).deletingLastPathComponent, &fs) == 0
        else { return nil }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fsgetpath(&buf, buf.count, &fs.f_fsid, file) > 0 else { return nil }
        let found = URL(fileURLWithPath: String(cString: buf))
        // In the Trash is gone, as far as putting it back goes.
        return found.pathComponents.contains(".Trash") || Rename.number(found) != file ? nil : found
    }
}

public enum History {
    public static var fileURL: URL { Correction.fileURL.deletingLastPathComponent().appending(path: "history.jsonl") }
    /// Room for a big Tidy without pushing out weeks of downloads (500 used to go in one afternoon).
    static let keep = 5000

    public static func add(_ e: HistoryEntry) {
        let url = fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        guard var line = try? enc.encode(e) else { return }
        line.append(0x0A)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
        trim(url, lines: keep)
    }

    public static func all() -> [HistoryEntry] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? dec.decode(HistoryEntry.self, from: Data($0.utf8)) }
    }

    static func save(_ list: [HistoryEntry]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let text = list.compactMap { (try? enc.encode($0)).map { String(decoding: $0, as: UTF8.self) } }.joined(separator: "\n")
        try? (text.isEmpty ? "" : text + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
    }

    public enum RevertError: Error { case gone, nameTaken, failed }

    /// Put the file back where and how it was. The file must still be where neatly left it.
    @discardableResult
    public static func revert(_ id: UUID) throws -> URL {
        var list = all()
        guard let i = list.firstIndex(where: { $0.id == id }) else { throw RevertError.gone }
        guard let now = list[i].current else { throw RevertError.gone }
        // Straight back to how this entry found it, even if the name changed again since (a pill edit, ↻).
        let back: URL
        do { back = try Rename.restore(now, to: URL(fileURLWithPath: list[i].from)) }
        catch CocoaError.fileWriteFileExists { throw RevertError.nameTaken }
        catch { throw RevertError.failed }
        list[i].reverted = true
        save(list)
        Feedback.undone(list[i])   // the name (or the folder) wasn't wanted: that teaches too
        return back
    }

    /// Undone some other way (the review window's Undo): mark it so History doesn't offer it again.
    public static func markReverted(_ urls: [URL]) {
        let paths = Set(urls.map(\.path))
        var list = all()
        var changed = false
        for i in list.indices where paths.contains(list[i].to) && list[i].reverted != true { list[i].reverted = true; changed = true }
        if changed { save(list) }
    }

    /// The most recent download neatly handled that's still undoable (for the menu's "Undo Last Download").
    /// Read from the end: the menu asks every time it opens, and the list can hold thousands of entries.
    public static func lastDownload() -> HistoryEntry? {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() {
            guard let e = try? dec.decode(HistoryEntry.self, from: Data(line.utf8)) else { continue }
            if e.kind == .download, e.reverted != true, e.current != nil { return e }
        }
        return nil
    }

    /// "Forget my history": the learning log, this list and the last tidy. Settings and rules stay.
    public static func forgetAll() {
        let dir = fileURL.deletingLastPathComponent()
        for f in ["history.jsonl", "corrections.jsonl", "last-tidy.json"] { try? FileManager.default.removeItem(at: dir.appending(path: f)) }
    }
}

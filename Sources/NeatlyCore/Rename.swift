import Foundation

/// Renaming with an undo trail: the original name is kept in an extended attribute on the file itself,
/// so undo works even after the app restarts or the file moves.
public enum Rename {
    static let attr = "dev.neatly.original-name"
    static let folderAttr = "dev.neatly.original-folder"
    /// Every earlier (name, folder), oldest first, so Undo goes back one step at a time.
    static let stepsAttr = "dev.neatly.steps"

    /// The file the marks were written for (its file number). Finder's Duplicate, cp and a copy to another disk
    /// take the marks along, but they are new files: their marks are ignored, and wiped the first time neatly
    /// marks them. Marks written before 0.6.9 carry no number and are trusted.
    static let fileAttr = "dev.neatly.file"

    struct Step: Codable { let name: String; let folder: String }

    static func number(_ url: URL) -> UInt64? {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        return UInt64(st.st_ino)
    }

    /// File numbers that last: APFS and Mac OS Extended. On other disks (FAT and exFAT drives, some servers) a
    /// file's number can change when it's renamed, so there it says nothing about copies.
    public static func lasting(_ url: URL) -> Bool {
        var fs = statfs()
        guard statfs(url.deletingLastPathComponent().path, &fs) == 0 else { return false }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return type == "apfs" || type == "hfs"
    }

    /// Carries marks that were written for another file?
    public static func isCopy(_ url: URL) -> Bool {
        guard let s = rawRead(url, fileAttr), let n = UInt64(s), let mine = number(url) else { return false }
        return n != mine && lasting(url)
    }

    /// About to write marks: a copy's borrowed marks go first, then the file is stamped as theirs.
    static func claim(_ url: URL) {
        if isCopy(url) {
            forget(url)
            for a in [Decision.keepAttr, "dev.filed.keep", "dev.namer.keep"] { removexattr(url.path, a, 0) }
        }
        if let n = number(url) { write(url, fileAttr, String(n)) }
    }

    /// A name that's safe to use: ":" shows up as "/" in Finder, a leading "." hides the file, and "/" would be
    /// read as a folder. Everything typed by a person (popup, pill, review window) passes through here.
    public static func clean(_ stem: String) -> String {
        var s = stem.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
        s = s.components(separatedBy: .newlines).joined(separator: " ")
        while let f = s.first, f == "." || f == " " || f == "-" { s.removeFirst() }
        s = s.trimmingCharacters(in: .whitespaces)
        // File names max out at 255 BYTES (an accented letter takes 2, an emoji 4): leave room for "-2" and the extension.
        while s.utf8.count > 200 { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Rename (and optionally move to `folder`). Never overwrites: adds -2, -3… instead.
    /// The undo information is written only once the move succeeded, so a failed rename leaves no trace.
    @discardableResult
    public static func apply(_ url: URL, to rawStem: String, in folder: URL? = nil) throws -> URL {
        let ext = url.pathExtension
        var stem = clean(rawStem)
        // Typed with the extension ("my report.pdf"): don't make it "my report.pdf.pdf".
        if !ext.isEmpty, stem.lowercased().hasSuffix("." + ext.lowercased()), stem.count > ext.count + 1 {
            stem = String(stem.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        guard !stem.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let dir = folder ?? url.deletingLastPathComponent()
        if folder != nil { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var target = dir.appending(path: ext.isEmpty ? stem : "\(stem).\(ext)")
        var n = 2
        // Never overwrite — but "Report.txt" → "report.txt" on a case-insensitive disk is the same file, not a clash.
        while FileManager.default.fileExists(atPath: target.path), !sameFile(target, url) {
            target = dir.appending(path: ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
            n += 1
        }
        if target.standardizedFileURL == url.standardizedFileURL { return url }
        // Read every mark before moving: a move to another disk makes a new file, whose marks are rewritten below.
        var history = steps(url)
        let firstName = originalName(url) ?? url.lastPathComponent
        let firstFolder = originalName(url) == nil ? url.deletingLastPathComponent().path : originalFolder(url)
        let kept = Decision.hasKeepMark(url)
        try move(url, to: target)
        claim(target)
        history.append(Step(name: url.lastPathComponent, folder: url.deletingLastPathComponent().path))
        write(target, stepsAttr, (try? JSONEncoder().encode(Array(history.suffix(20)))).map { String(decoding: $0, as: UTF8.self) } ?? "")
        // The very first name and folder, kept across repeated renames.
        write(target, attr, firstName)
        if let firstFolder { write(target, folderAttr, firstFolder) }
        if kept { Decision.markKeep(target) }
        return target
    }

    /// The undo trail after a step back (rewritten whole: a move to another disk made a new file).
    static func rewrite(_ url: URL, _ history: [Step], _ firstName: String?, _ firstFolder: String?) {
        write(url, stepsAttr, (try? JSONEncoder().encode(history)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        if let firstName { write(url, attr, firstName) }
        if let firstFolder { write(url, folderAttr, firstFolder) }
    }

    static func originalFolder(_ url: URL) -> String? {
        read(url, folderAttr) ?? read(url, "dev.filed.original-folder") ?? read(url, "dev.namer.original-folder")
    }

    public static func originalName(_ url: URL) -> String? { read(url, attr) ?? read(url, "dev.filed.original-name") ?? read(url, "dev.namer.original-name") }   // + old names

    static func steps(_ url: URL) -> [Step] {
        guard let s = read(url, stepsAttr), let list = try? JSONDecoder().decode([Step].self, from: Data(s.utf8)) else { return [] }
        return list
    }

    /// A mark, unless the file is a copy that only borrowed it.
    static func read(_ url: URL, _ name: String) -> String? {
        isCopy(url) ? nil : rawRead(url, name)
    }

    static func rawRead(_ url: URL, _ name: String) -> String? {
        let len = getxattr(url.path, name, nil, 0, 0, 0)
        guard len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard getxattr(url.path, name, &buf, len, 0, 0) == len else { return nil }
        return String(decoding: buf, as: UTF8.self)
    }

    static func write(_ url: URL, _ name: String, _ value: String) {
        let bytes = Array(value.utf8)
        _ = setxattr(url.path, name, bytes, bytes.count, 0, 0)
    }

    static func forget(_ url: URL) {
        for a in [attr, folderAttr, stepsAttr, fileAttr, "dev.filed.original-name", "dev.filed.original-folder",
                  "dev.namer.original-name", "dev.namer.original-folder"] { removexattr(url.path, a, 0) }
    }

    /// The same file under two names? ("Report.txt" and "report.txt" on a case-insensitive disk.)
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let ia = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let ib = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        return ia != nil && ia?.isEqual(ib) == true
    }

    /// Move, never overwriting another file. Only the letter case changes: go through a temporary name, or the move
    /// would see "already exists".
    static func move(_ url: URL, to target: URL) throws {
        if target.path != url.path, FileManager.default.fileExists(atPath: target.path) {
            guard sameFile(target, url) else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: target.path])
            }
            let temp = target.deletingLastPathComponent().appending(path: ".neatly-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: url, to: temp)
            try FileManager.default.moveItem(at: temp, to: target)
        } else {
            try FileManager.default.moveItem(at: url, to: target)
        }
    }

    /// Put a file back to an earlier name and folder (History's Revert), skipping any steps since (a name you
    /// typed in the pill, another suggestion). Works without the undo marks too (a read-only file can't keep them).
    @discardableResult
    public static func restore(_ url: URL, to earlier: URL) throws -> URL {
        var history = steps(url)
        let folder = earlier.deletingLastPathComponent().path
        if let k = history.lastIndex(where: { $0.name == earlier.lastPathComponent && $0.folder == folder }) {
            history = Array(history[..<k])
        } else { history = [] }
        let firstName = originalName(url), firstFolder = originalFolder(url)
        try move(url, to: earlier)
        claim(earlier)
        if history.isEmpty { forget(earlier) } else { rewrite(earlier, history, firstName, firstFolder) }
        Decision.markKeep(earlier)   // put back on purpose: the watchers mustn't name it again
        return earlier
    }

    /// Undo the last rename (one step back). `all`: straight back to the very first name and folder.
    @discardableResult
    public static func undo(_ url: URL, all: Bool = false) throws -> URL? {
        var history = steps(url)
        let back: Step
        if !all, let last = history.popLast() {
            back = last
        } else if let name = originalName(url) {
            back = Step(name: name, folder: originalFolder(url) ?? url.deletingLastPathComponent().path)
            history = []
        } else if let first = history.first {
            back = first; history = []
        } else { return nil }
        let target = URL(fileURLWithPath: back.folder).appending(path: back.name)
        let firstName = originalName(url), firstFolder = originalFolder(url)
        try move(url, to: target)
        claim(target)
        if history.isEmpty { forget(target) } else { rewrite(target, history, firstName, firstFolder) }
        Decision.markKeep(target)   // put back on purpose: the watchers mustn't name it again
        return target
    }
}

/// What a file is right now: if any of this changes between "neatly looked" and "neatly acts", it's not the same file.
public struct FileStamp: Equatable, Sendable {
    let inode: UInt64, device: Int32, size: Int64, modified: Double
    public init?(_ url: URL) {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return nil }
        inode = UInt64(st.st_ino); device = st.st_dev; size = Int64(st.st_size)
        modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }
}

/// The project was called "namer", then "filed": move their settings and corrections to the new folder once.
public func migrateFromOldName() {
    for name in ["filed", "namer"] { migrate(from: name) }
}

func migrate(from name: String) {
    let fm = FileManager.default
    let support = fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
    let old = support.appending(path: name), new = support.appending(path: "neatly")
    guard fm.fileExists(atPath: old.path) else { return }
    if !fm.fileExists(atPath: new.path) { try? fm.moveItem(at: old, to: new); return }
    // Both exist (the old service wrote while we moved): append old corrections, then drop the old folder.
    let oldLog = old.appending(path: "corrections.jsonl"), newLog = new.appending(path: "corrections.jsonl")
    if let extra = try? Data(contentsOf: oldLog) {
        if let h = try? FileHandle(forWritingTo: newLog) { h.seekToEndOfFile(); h.write(extra); try? h.close() }
        else { try? extra.write(to: newLog) }
    }
    for f in ["style.json", "last-tidy.json"] where !fm.fileExists(atPath: new.appending(path: f).path) {
        try? fm.moveItem(at: old.appending(path: f), to: new.appending(path: f))
    }
    try? fm.removeItem(at: old)
}

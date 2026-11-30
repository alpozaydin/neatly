import Foundation

// Learning from how you answer, beyond the names themselves (those teach the model through `Examples`):
//
// - Afterwards (`Feedback`). Renaming or moving a file neatly named, or undoing it, says the same as an edit in
//   the popup would have, so it's written to the learning log too.
// - When to ask (`Habits`). For each kind of download (the site it came from × the kind of file), how you
//   answered lately. Always yes, unchanged → neatly renames without asking, with Undo. Always "Leave as is" →
//   it stops suggesting. An Undo, an edit or a later rename brings the popup back, and it checks in now and then.
//
// Everything is counted from corrections.jsonl, which you can read and delete; nothing is trained or hidden.

public enum Habits {
    /// "northfield.edu pdf": downloads of one kind from one site. Any subdomain counts as the site
    /// (lms2025f.northfield.edu and lms2026f.northfield.edu are the same school).
    /// A shared site (Gmail, Slack, Drive) keeps its own host: mail.google.com isn't drive.google.com.
    public static func situation(host: String?, file: String) -> String {
        let where_ = isShared(host) ? host!.lowercased().replacingOccurrences(of: "www.", with: "") : site(host)
        return "\(where_) \(kind(of: file))"
    }

    /// Sites that many unrelated files come from: webmail, chat, cloud drives, social sites, search. One file from
    /// there says nothing about the next one, so they never get "Always do this" or a move without a popup.
    public static func isShared(_ host: String?) -> Bool {
        guard let h = host?.lowercased(), !h.isEmpty else { return false }
        if ["mail.", "webmail.", "outlook.", "web.", "drive.", "docs."].contains(where: { h.hasPrefix($0) }) { return true }
        let s = site(h)
        if s.hasPrefix("google.") || s.hasPrefix("yandex.") || s.hasPrefix("yahoo.") { return true }
        let shared: Set<String> = [
            "googleusercontent.com", "slack.com", "slack-edge.com", "whatsapp.com", "whatsapp.net", "discord.com",
            "discordapp.com", "discordapp.net", "telegram.org", "live.com", "office.com", "office365.com", "sharepoint.com",
            "icloud.com", "dropbox.com", "dropboxusercontent.com", "wetransfer.com", "box.com", "proton.me", "protonmail.com",
            "x.com", "twitter.com", "twimg.com", "linkedin.com", "licdn.com", "facebook.com", "fbcdn.net", "instagram.com",
            "cdninstagram.com", "messenger.com", "zoom.us", "notion.so", "notion.site", "bing.com", "duckduckgo.com",
            "reddit.com", "redd.it", "tenor.com", "giphy.com", "imgur.com",
        ]
        return shared.contains(s)
    }

    /// Your "Always do this" folder for files from `host`. A rule made for one subdomain also covers the site's
    /// others (lms2025f → lms2026f next term), except on shared sites.
    public static func rule(for host: String?, in rules: [String: String]) -> String? {
        guard let host, !rules.isEmpty else { return nil }
        if let exact = rules[host] { return exact }
        guard !isShared(host) else { return nil }
        let s = site(host)
        return rules.keys.sorted().first { !isShared($0) && site($0) == s }.flatMap { rules[$0] }
    }

    /// The site's own name: "files.slack.com" → "slack.com", "www.ticaretsicil.gov.tr" → "ticaretsicil.gov.tr".
    public static func site(_ host: String?) -> String {
        guard let h = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")), !h.isEmpty else { return "-" }
        let parts = h.split(separator: ".").map(String.init)
        guard parts.count > 2, Int(parts.last!) == nil else { return h }   // short already, or an IP address
        let second: Set<String> = ["com", "edu", "gov", "org", "net", "co", "ac", "gen", "bel", "k12", "ltd", "plc", "web", "biz"]
        let n = parts.last!.count == 2 && second.contains(parts[parts.count - 2]) ? 3 : 2
        return parts.suffix(n).joined(separator: ".")
    }

    /// What kind of file, coarsely: how you treat one PDF says a lot about the next PDF, little about a zip.
    public static func kind(of file: String) -> String {
        let ext = (file as NSString).pathExtension.lowercased()
        let kinds: [(String, Set<String>)] = [
            ("image", ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp", "svg"]),
            ("pdf", ["pdf"]),
            ("document", ["doc", "docx", "pages", "odt", "rtf", "txt", "md", "html", "htm", "epub"]),
            ("sheet", ["xls", "xlsx", "csv", "numbers", "ods", "tsv"]),
            ("slides", ["ppt", "pptx", "key", "odp"]),
            ("archive", ["zip", "tar", "gz", "tgz", "xz", "7z", "rar", "bz2"]),
            ("media", ["mp3", "mp4", "mov", "m4a", "opus", "wav", "aac", "webm", "mkv"]),
        ]
        return kinds.first { $0.1.contains(ext) }?.0 ?? "other"
    }

    public enum Answer: String, Sendable { case yes, edited, left }

    /// One name idea neatly offered for a download, and how it ended: your answer in the popup, changed by what you
    /// did afterwards (accepted, then renamed in Finder two days later = edited). nil = nobody answered.
    struct Record {
        let situation: String
        var answer: Answer?
        let quiet: Bool
        let folderIdea: Bool
        var folderKept: Bool?
        let date: Date
    }

    static func records(_ log: [Correction]) -> [Record] {
        var out: [Record] = []
        var byFile: [String: Int] = [:]   // "original|name it has now" → its record
        for c in log {
            if c.later == true {
                guard let i = byFile["\(c.original)|\(c.suggested)"] else { continue }
                if c.chosen.isEmpty { out[i].answer = .left }
                else if c.chosen != c.suggested, out[i].answer != .left { out[i].answer = .edited }
                if let f = c.chosenFolder, f != c.suggestedFolder { out[i].folderKept = false }
                if !c.chosen.isEmpty { byFile["\(c.original)|\(c.chosen)"] = i }   // a later change refers to the new name
                continue
            }
            // Downloads with a name idea only: a folder-only popup, a screenshot pill and the review window are
            // other questions.
            guard c.via != "kept", c.via != "tidy", c.shot != true,
                  !c.original.hasPrefix("Screenshot "), !c.original.hasPrefix("Screen Shot ") else { continue }
            let answer: Answer? = c.auto == true ? nil : c.chosen.isEmpty ? .left : c.chosen == c.suggested ? .yes : .edited
            let kept: Bool? = c.suggestedFolder == nil || c.auto == true ? nil : c.chosenFolder == c.suggestedFolder
            out.append(Record(situation: situation(host: c.source, file: c.original), answer: answer, quiet: c.quiet == true,
                              folderIdea: c.suggestedFolder != nil, folderKept: kept, date: c.date))
            byFile["\(c.original)|\(c.chosen.isEmpty ? (c.original as NSString).deletingPathExtension : c.chosen)"] = out.count - 1
        }
        return out
    }

    public enum Plan: String, Sendable { case ask, renameQuietly, leaveQuietly }

    /// What you did with files like this lately, and what neatly will do with the next one.
    public struct Habit: Sendable {
        public let situation: String
        public let yes: Int, edited: Int, left: Int
        public let plan: Plan
        /// In words, for the neatly window: "PDFs from northfield.edu".
        public var label: String { Habits.label(situation) }
    }

    /// At least this many answers before neatly stops asking…
    static let minAnswers = 5
    /// …and the last few must all be the same.
    static let streak = 4
    /// Handled quietly this many times in a row → ask once anyway, so a change of mind is noticed.
    static let checkInEvery = 8
    /// Only recent answers count: what you did a year ago says little.
    static let window = 20

    public static func plan(host: String?, file: String, folderIdea: Bool, log: [Correction] = Correction.all(),
                            askAgain: [String: Date] = [:]) -> Plan {
        // From a shared site, a folder idea is a guess about one file: never moved without a popup.
        if folderIdea && isShared(host) { return .ask }
        return decide(situation(host: host, file: file), folderIdea: folderIdea, records: records(log), askAgain: askAgain)
    }

    static func decide(_ s: String, folderIdea: Bool, records: [Record], askAgain: [String: Date]) -> Plan {
        let since = askAgain[s] ?? .distantPast
        let mine = records.filter { $0.situation == s && $0.date > since }
        let answered = mine.filter { $0.answer != nil }.suffix(window)
        guard answered.count >= minAnswers else { return .ask }
        // Handled quietly many times since you last answered: ask this once.
        let lastAnswer = mine.lastIndex { $0.answer != nil } ?? -1
        if mine.suffix(from: lastAnswer + 1).filter(\.quiet).count >= checkInEvery - 1 { return .ask }
        let n = Double(answered.count)
        func share(_ a: Answer) -> Double { (Double(answered.filter { $0.answer == a }.count) + 1) / (n + 2) }   // Laplace: never 100% sure
        let recent = answered.suffix(streak).map(\.answer)
        if recent.allSatisfy({ $0 == .yes }), share(.yes) >= 0.75 {
            // Moving it too? Only if you also kept the suggested folder the last few times one was suggested.
            if folderIdea {
                let folders = mine.compactMap(\.folderKept).suffix(3)
                guard folders.count == 3, folders.allSatisfy({ $0 }) else { return .ask }
            }
            return .renameQuietly
        }
        if recent.allSatisfy({ $0 == .left }), share(.left) >= 0.75 { return .leaveQuietly }
        return .ask
    }

    /// Every kind of download you've answered for, most answered first.
    public static func all(log: [Correction] = Correction.all(), askAgain: [String: Date] = [:]) -> [Habit] {
        let recs = records(log)
        let groups = Dictionary(grouping: recs, by: \.situation)
        return groups.compactMap { s, rs -> Habit? in
            let since = askAgain[s] ?? .distantPast
            let answered = rs.filter { $0.answer != nil && $0.date > since }.suffix(window)
            guard !answered.isEmpty else { return nil }
            func count(_ a: Answer) -> Int { answered.filter { $0.answer == a }.count }
            return Habit(situation: s, yes: count(.yes), edited: count(.edited), left: count(.left),
                         plan: decide(s, folderIdea: false, records: recs, askAgain: askAgain))
        }
        .sorted { ($0.yes + $0.edited + $0.left, $0.situation) > ($1.yes + $1.edited + $1.left, $1.situation) }
    }

    public static func label(_ situation: String) -> String {
        let parts = situation.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return situation }
        let kind = ["image": "Images", "pdf": "PDFs", "document": "Documents", "sheet": "Spreadsheets",
                    "slides": "Slides", "archive": "Archives", "media": "Audio and video"][parts[1]] ?? "Files"
        return parts[0] == "-" ? "\(kind) from an unknown source" : "\(kind) from \(parts[0])"
    }
}

public enum Feedback {
    /// Where each recently named file was when neatly last looked (History entry id → path).
    static var stateURL: URL { Correction.fileURL.deletingLastPathComponent().appending(path: "feedback.json") }

    /// Look at what became of the files neatly named lately. A file you renamed or moved since is a lesson,
    /// saved to the learning log like an edit in the popup. Returns the new lessons.
    @discardableResult
    public static func sweep(now: Date = Date(), days: Double = 14) -> [Correction] {
        let recent = History.all().filter { now.timeIntervalSince($0.date) < days * 86_400 && $0.reverted != true }
        // One entry per file: when neatly changed a file again (the pill, the review window), the newest says what it did last.
        var newest: [String: HistoryEntry] = [:]
        for e in recent { newest[e.file.map { "#\($0)" } ?? e.to] = e }
        var state = load()
        let log = Correction.all()
        var lessons: [Correction] = []
        for e in newest.values.sorted(by: { $0.date < $1.date }) {
            guard let here = e.current else { continue }   // gone, in the Trash, or on another disk: nothing to learn
            let last = URL(fileURLWithPath: state[e.id.uuidString] ?? e.to)
            guard here.standardizedFileURL.path != last.standardizedFileURL.path else { continue }
            state[e.id.uuidString] = here.path
            let oldName = last.deletingPathExtension().lastPathComponent, newName = here.deletingPathExtension().lastPathComponent
            let oldFolder = last.deletingLastPathComponent().standardizedFileURL.path
            let newFolder = here.deletingLastPathComponent().standardizedFileURL.path
            guard oldName != newName || oldFolder != newFolder else { continue }   // only the extension's case changed
            let from = URL(fileURLWithPath: e.from)
            // Back to the name and folder it came with: that's an undo (Finder, or `neatly undo`), not a new name.
            let undone = newName == from.deletingPathExtension().lastPathComponent
                && newFolder == from.deletingLastPathComponent().standardizedFileURL.path
            let asked = popup(for: e, in: log)
            var lesson = Correction(original: asked?.original ?? from.lastPathComponent, suggested: oldName,
                                    chosen: undone ? "" : newName, via: undone ? "undo" : "later",
                                    source: asked?.source ?? e.host, title: asked?.title,
                                    suggestedFolder: oldFolder, chosenFolder: undone || oldFolder == newFolder ? nil : newFolder,
                                    context: asked?.context, later: true, shot: e.kind == .screenshot ? true : nil)
            lesson.stem = asked?.stem   // what kind of file it was ("invoice…"), for the folder it was moved to
            lesson.save()
            lessons.append(lesson)
        }
        save(state)
        return lessons
    }

    /// Undo or Revert of something neatly did: the name (or the folder) wasn't wanted.
    public static func undone(_ e: HistoryEntry) {
        let to = URL(fileURLWithPath: e.to), from = URL(fileURLWithPath: e.from)
        let asked = popup(for: e, in: Correction.all())
        Correction(original: asked?.original ?? from.lastPathComponent, suggested: to.deletingPathExtension().lastPathComponent,
                   chosen: "", via: "undo", source: asked?.source ?? e.host, title: asked?.title,
                   suggestedFolder: to.deletingLastPathComponent().path, context: asked?.context, later: true,
                   shot: e.kind == .screenshot ? true : nil).save()
    }

    /// The popup (or pill) answer that led to this History entry: same file name, within a few minutes.
    static func popup(for e: HistoryEntry, in log: [Correction]) -> Correction? {
        let name = URL(fileURLWithPath: e.to).deletingPathExtension().lastPathComponent
        let original = URL(fileURLWithPath: e.from).lastPathComponent
        return log.last { c in
            c.later != true && abs(c.date.timeIntervalSince(e.date)) < 900
                && (c.chosen == name || c.original == original)
        }
    }

    static func load() -> [String: String] {
        guard let d = try? Data(contentsOf: stateURL) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
    }

    static func save(_ state: [String: String]) {
        // Entries older than the window are never looked at again: don't keep them.
        let alive = Set(History.all().map(\.id.uuidString))
        let kept = state.filter { alive.contains($0.key) }
        try? FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(kept) { try? d.write(to: stateURL, options: .atomic) }
    }
}

public enum Lessons {
    /// Words you just kept adding in front of your names ("expo-07 …" for the photos of one event): for the next few
    /// hours, new files of that kind start with them too, ready to keep or delete. Removing them once stops it.
    /// Screenshots, downloaded pictures and documents are separate: a tag for event photos isn't one for screenshots.
    public static func recentTag(group: String, now: Date = Date(), log: [Correction] = Correction.all(),
                                 hours: Double = 3) -> [String]? {
        let recent = log.filter { c in
            !c.chosen.isEmpty && c.auto != true && c.date <= now && now.timeIntervalSince(c.date) < hours * 3600
                && Self.group(of: c) == group
        }
        guard let last = recent.last else { return nil }
        // The words in front that you typed yourself (a tag neatly offered and you kept counts as yours).
        func lead(_ c: Correction) -> [String] {
            let offered = Set(Style.tokens(c.suggested)).subtracting(Style.tokens(c.tag ?? ""))
            return Array(Style.tokens(c.chosen).prefix { !offered.contains($0) })
        }
        let mine = lead(last)
        guard !mine.isEmpty else { return nil }   // your latest name didn't start with them: stop
        var best: [String] = []
        for c in recent.dropLast() {
            let common = Array(zip(mine, lead(c)).prefix { $0 == $1 }.map(\.0))
            if common.count > best.count { best = common }
        }
        guard best.joined().count >= 3 else { return nil }
        return best
    }

    /// "shot", "image", "pdf"…: which kind of file a tag belongs to.
    public static func group(screenshot: Bool, file: String) -> String { screenshot ? "shot" : Habits.kind(of: file) }

    static func group(of c: Correction) -> String {
        group(screenshot: c.shot == true || c.original.hasPrefix("Screenshot ") || c.original.hasPrefix("Screen Shot "),
              file: c.original)
    }

    /// How often neatly's name was right the first time: names you kept unchanged (in the popup, or handled without
    /// asking and never undone or renamed), out of all it offered for downloads, in the `days` before `until`.
    public static func rightFirstTime(log: [Correction] = Correction.all(), days: Double = 30,
                                      until: Date = Date()) -> (right: Int, of: Int) {
        let from = until.addingTimeInterval(-days * 86_400)
        let recs = Habits.records(log).filter { $0.date > from && $0.date <= until }
        let right = recs.filter { $0.answer == .yes || ($0.answer == nil && $0.quiet) }.count
        let of = recs.filter { $0.answer != nil || $0.quiet }.count
        return (right, of)
    }
}

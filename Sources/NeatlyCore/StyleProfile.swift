import Foundation

/// How a person names files, learned from names they already chose. Only names are read, never contents.
public struct StyleProfile: Codable, Sendable, Equatable {
    public var separator = " "       // " " (default: "Turkish Airlines Boarding Pass"), "-", "_"
    public var lowercase = false     // false → Title Case (default); true → lowercase ("turkish-airlines-boarding-pass")
    public var suffix: String?       // e.g. initials: "JKL" in "Nimbus AI Model - JKL"
    public var learnedFrom = 0       // how many names this is based on
    public var examples: [String] = []
    // Settings you choose (neatly style --length … --date … --app …). Optional so older style.json files still load.
    public var length: Length?       // nil = short
    public var date: DatePosition?   // nil = no date
    public var appName: Bool?        // screenshots: add the app they were taken in ("… in Safari")
    public var copyScreenshots: Bool? // screenshots: also put the image on the clipboard
    public var countdown: Int?        // download popup: seconds before it saves by itself (0 = wait)
    public var leaveIfAway: Bool?     // download popup: when nobody answers, change nothing (nil = keep the new name, in Downloads)
    public var watchDownloads: Bool?  // nil/true = suggest names for new downloads
    public var watchScreenshots: Bool? // nil/true = name new screenshots
    public var appearance: String?    // "light" / "dark"; nil = follow the Mac
    public var autoUpdate: Bool?      // nil/true = keeps itself up to date (website/Homebrew version); false = turned off
    public var onlineLookups: Bool?   // nil/true = look up paper titles on arXiv (the only lookup that leaves your Mac)
    public var rules: [String: String]? // "Always do this": downloads from this site → this folder
    public var askLess: Bool?          // nil/true = files you always answer the same way are handled without a popup
    public var generalNames: Bool?     // nil/true = "transcript.pdf" gets a specific name too; false = left as it is
    public var askAgain: [String: Date]? // "Ask again" for one kind of file: answers before this date don't count

    public enum Length: String, Codable, Sendable, CaseIterable {
        case short, standard, detailed
        /// Words the model may use, and the limits for the whole name.
        public var modelWords: ClosedRange<Int> { switch self { case .short: 1...3; case .standard: 2...5; case .detailed: 4...8 } }
        /// Screenshots get a little more room: "lunch plan" says less than "sunday family lunch chat".
        public var screenshotWords: ClosedRange<Int> { switch self { case .short: 2...5; case .standard: 3...6; case .detailed: 4...8 } }
        public var screenshotMaxWords: Int { switch self { case .short: 6; case .standard: 7; case .detailed: 10 } }
        public var maxWords: Int { switch self { case .short: 4; case .standard: 6; case .detailed: 10 } }
        public var maxLength: Int { switch self { case .short: 40; case .standard: 60; case .detailed: 90 } }
        /// What people see (menu and window say the same thing).
        public var label: String { switch self { case .short: "Short"; case .standard: "Medium"; case .detailed: "Long" } }
    }
    public enum DatePosition: String, Codable, Sendable, CaseIterable { case prefix, suffix }

    public var len: Length { length ?? .short }

    public static let standard = StyleProfile()

    public init() {}

    /// Turn a canonical name (lowercase-kebab) into this person's style.
    /// How the file itself writes brand names and acronyms: "BrightPath", "iPhone", "GPS", "II". An all-caps word
    /// only counts on a line that also has lowercase, so a heading in capitals ("PRODUCT ENGINES") isn't an acronym.
    public static func casing(in texts: [String]) -> [String: String] {
        let camel = try! Regex("^([A-Z][a-z]+([A-Z][a-z]+)+|i[A-Z][a-z]+)$")
        let acronym = try! Regex("^[A-Z]{2,5}$")
        var out: [String: String] = [:], plain = Set<String>()
        for line in texts.flatMap({ $0.split(whereSeparator: \.isNewline) }) {
            let mixed = line.contains(where: \.isLowercase)
            for raw in line.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let w = String(raw), low = w.lowercased()
                if w.wholeMatch(of: camel) != nil || (mixed && w.wholeMatch(of: acronym) != nil) { out[low] = out[low] ?? w }
                else if w != w.uppercased() { plain.insert(low) }   // also written as a normal word: not an acronym
            }
        }
        return out.filter { k, v in v.wholeMatch(of: camel) != nil || !plain.contains(k) }
    }

    public func render(_ kebab: String, date d: Date? = nil, app: String? = nil, casing: [String: String] = [:]) -> String {
        var parts = kebab.split(separator: "-").map(String.init)
        if appName == true, let app, !app.isEmpty { parts += ["in"] + Style.words(app) }   // shot-name-in-safari
        // Names with spaces read like a title, so short forms are spelled out: "nov26" → "Nov 2026",
        // "fall26" → "Fall 2026", "hw2" → "HW 2", "lecture5" → "Lecture 5". Dashes keep the compact forms.
        if separator == " " { parts = parts.flatMap { Self.spelledOut($0) } }
        if !lowercase {
            let small: Set<String> = ["a", "an", "the", "of", "in", "on", "for", "and", "or", "to", "with", "at", "by", "from"]
            parts = parts.enumerated().map { i, w in
                if let c = casing[w], !(i > 0 && small.contains(w)) { return c }                 // BrightPath, GPS
                if w.wholeMatch(of: /[a-z]{2,5}\d{3,4}/) != nil { return w.uppercased() }        // course codes: CS331 (not Nov26, iPad13)
                if ["hw", "ai", "ml", "cv", "pdf", "ui", "ux", "api", "tv", "uk", "us", "eu", "faq", "id", "pr", "irs", "nasa", "nyc", "usa", "vat", "dmv", "gps"].contains(w) { return w.uppercased() }
                return (i > 0 && small.contains(w)) || w.first?.isLetter != true ? w : w.prefix(1).uppercased() + w.dropFirst()
            }
        }
        var out = parts.joined(separator: separator)
        if let suffix { out += (separator == " " ? " - " : separator) + suffix }
        if let date, let d {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
            let stamp = f.string(from: d)
            out = date == .prefix ? stamp + separator + out : out + separator + stamp
        }
        return out
    }

    /// "nov26" → ["nov", "2026"], "fall26" → ["fall", "2026"], "hw2" → ["hw", "2"], "lecture5" → ["lecture", "5"].
    static func spelledOut(_ w: String) -> [String] {
        if let m = w.wholeMatch(of: /(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|fall|spring|summer|winter)(\d{2})/) {
            return [String(m.1), "20" + m.2]
        }
        if let m = w.wholeMatch(of: /(hw|lab|lecture|ch|week|quiz|midterm|rec|part|unit|session)(\d{1,2})/) {
            let word = ["ch": "chapter", "rec": "recitation"][String(m.1)] ?? String(m.1)
            return [word, String(m.2)]
        }
        return [w]
    }

    // MARK: Learning

    public struct FolderStyle: Sendable {
        public let folder: String
        public let profile: StyleProfile
    }

    /// Learn one profile per folder, plus an overall one: each folder gets one vote, so one big folder can't win alone.
    /// `agreement` is the winning style's share of folders; below ~0.6 the person uses different styles in different places.
    public static func learn(roots: [URL], maxDepth: Int = 3)
        -> (overall: StyleProfile, agreement: Double, folders: [FolderStyle]) {
        var byFolder: [String: [String]] = [:]
        for root in roots {
            walk(root, depth: 0, maxDepth: maxDepth) { url in
                guard let name = chosenName(url) else { return }
                byFolder[url.deletingLastPathComponent().path, default: []].append(name)
            }
        }
        let folders = byFolder.filter { $0.value.count >= 3 }
            .map { FolderStyle(folder: $0.key, profile: learn(names: $0.value)) }
            .sorted { $0.folder < $1.folder }
        var overall = learn(names: byFolder.values.flatMap { $0 })
        var votes: [String: Int] = [:]
        for f in folders { votes["\(f.profile.separator)|\(f.profile.lowercase)", default: 0] += 1 }
        guard let (key, n) = votes.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { return (overall, 0, folders) }
        let parts = key.split(separator: "|", omittingEmptySubsequences: false)
        overall.separator = String(parts[0]); overall.lowercase = parts[1] == "true"; overall.suffix = nil
        return (overall, Double(n) / Double(folders.count), folders)
    }

    public static func learn(names: [String]) -> StyleProfile {
        var p = StyleProfile()
        p.learnedFrom = names.count
        p.examples = Array(names.prefix(5))
        guard !names.isEmpty else { return p }

        // Separator: vote among names that have more than one word.
        var votes: [String: Int] = [:]
        for n in names {
            let counts = ["-": n.filter { $0 == "-" }.count, "_": n.filter { $0 == "_" }.count,
                          " ": n.filter { $0 == " " }.count]
            if let best = counts.max(by: { $0.value < $1.value }), best.value > 0 { votes[best.key, default: 0] += 1 }
        }
        p.separator = votes.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key ?? "-"   // a tie: the same answer every time

        // Case: Title Case only counts words like "Model"; acronyms (CS315, JKL, AI) say nothing.
        let words = names.flatMap { $0.split(whereSeparator: { "-_ ".contains($0) }) }
            .filter { $0.first?.isLetter == true && $0 != $0.uppercased() }
        let titled = words.filter { $0.first!.isUppercase }.count
        p.lowercase = words.isEmpty || Double(titled) / Double(words.count) < 0.5

        // Suffix: the same initials (2–4 capitals) ending at least 2 names and 40% of them. "Nimbus Model - JKL"
        // Not a word that ends names for its own sake: "Google CV", "Calculus II", "Passport TR".
        let notInitials: Set<String> = ["II", "III", "IV", "VI", "VII", "VIII", "IX", "XI", "XII", "CV", "TR", "UK", "US",
                                        "USA", "EU", "AI", "ML", "PDF", "HW", "ID", "TV", "UI", "UX", "API", "FAQ", "PR",
                                        "IRS", "VAT", "GPS", "NYC", "CEO", "CTO", "MBA", "PHD", "BSC", "MSC", "DOC", "FINAL"]
        var last: [String: Int] = [:]
        for n in names {
            if let t = n.split(whereSeparator: { "-_ ".contains($0) }).last, (2...4).contains(t.count),
               t.allSatisfy({ $0.isUppercase }), !notInitials.contains(String(t)) {
                last[String(t), default: 0] += 1
            }
        }
        if let (t, c) = last.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), c >= 2, Double(c) / Double(names.count) >= 0.4 {
            p.suffix = t
        }
        return p
    }

    // MARK: Which names count as "chosen by the user"

    static let skipDirs: Set<String> = ["node_modules", "venv", ".venv", "__pycache__", "build", "dist", "Library",
                                        "Applications", "site-packages", "DerivedData"]
    static let codeExts: Set<String> = ["py", "c", "h", "cpp", "swift", "js", "ts", "java", "go", "rs", "sh", "json",
                                        "toml", "yaml", "yml", "lock", "txt", "md", "o", "pyc", "ipynb", "html", "css"]
    static let boring: Set<String> = ["readme", "license", "requirements", "pyproject", "makefile", "data", "tests",
                                      "test", "examples", "common", "code", "src", "docs", "assets", "output", "logs"]

    /// The name's stem if it looks like something a person typed; nil for code, generated and long titles.
    static func chosenName(_ url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        if codeExts.contains(ext) { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        if boring.contains(stem.lowercased()) || Decision.junkReason(stem) != nil { return nil }
        let words = stem.split(whereSeparator: { "-_ ".contains($0) })
        guard (1...6).contains(words.count) else { return nil }   // 10-word textbook titles weren't typed by you
        return stem
    }

    static func walk(_ dir: URL, depth: Int, maxDepth: Int, _ visit: (URL) -> Void) {
        guard depth <= maxDepth,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey],
                                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return }
        for u in items {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            // Inside a code repo, names follow code conventions, not how you name documents.
            if isDir, FileManager.default.fileExists(atPath: u.appending(path: ".git").path) { continue }
            visit(u)
            if isDir, !skipDirs.contains(u.lastPathComponent) { walk(u, depth: depth + 1, maxDepth: maxDepth, visit) }
        }
    }

    // MARK: Storage — one small JSON file the user can read, edit or delete.

    public static var fileURL: URL {
        // NEATLY_DATA_DIR: tests use their own folder, so they never touch your corrections or style.
        if let d = ProcessInfo.processInfo.environment["NEATLY_DATA_DIR"] { return URL(fileURLWithPath: d).appending(path: "style.json") }
        return FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/neatly/style.json")
    }

    public static func load() -> StyleProfile? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(StyleProfile.self, from: data)
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: Self.fileURL, options: .atomic)   // never half a file
    }

    /// When style.json was last written (nil = there is none).
    public static func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }
}

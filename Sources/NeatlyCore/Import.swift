import Foundation

/// Bringing over what another copy of neatly remembers: the App Store version keeps its data in its own private
/// folder, so moving from the website version would otherwise start from zero (your style, rules, History, and the
/// names you chose, which teach future names). Merged in, never overwriting what this copy already has.
public enum DataImport {
    /// Where the website, Homebrew and Terminal versions keep their data.
    public static var websiteVersionFolder: URL { Home.real.appending(path: "Library/Application Support/neatly") }

    /// Merge `old` (another copy's data folder) into `dir`. Returns what came over, for the log (empty = nothing).
    @discardableResult
    public static func merge(from old: URL, into dir: URL) -> [String] {
        let fm = FileManager.default
        guard old.standardizedFileURL.path != dir.standardizedFileURL.path else { return [] }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var done: [String] = []

        // Style and rules. This copy's own choices win; rules and a learned style it doesn't have come over.
        if let data = try? Data(contentsOf: old.appending(path: "style.json")),
           let theirs = try? JSONDecoder().decode(StyleProfile.self, from: data) {
            let mineURL = dir.appending(path: "style.json")
            var merged = theirs
            if let d = try? Data(contentsOf: mineURL), let mine = try? JSONDecoder().decode(StyleProfile.self, from: d) {
                merged = mine
                let rules = (theirs.rules ?? [:]).merging(mine.rules ?? [:]) { _, own in own }
                merged.rules = rules.isEmpty ? nil : rules
                if mine.learnedFrom == 0 && theirs.learnedFrom > 0 {
                    merged.separator = theirs.separator; merged.lowercase = theirs.lowercase
                    merged.suffix = theirs.suffix; merged.learnedFrom = theirs.learnedFrom; merged.examples = theirs.examples
                }
            }
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if merged != (try? Data(contentsOf: mineURL)).flatMap({ try? JSONDecoder().decode(StyleProfile.self, from: $0) }),
               let out = try? enc.encode(merged), (try? out.write(to: mineURL)) != nil {
                done.append("style")
            }
        }

        // The names you chose (they teach future names) and History: both lists, oldest first, nothing twice.
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        func lines(_ url: URL) -> [Substring] {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true)
        }
        func write<T: Encodable>(_ list: [T], to url: URL) -> Bool {
            let text = list.compactMap { (try? enc.encode($0)).map { String(decoding: $0, as: UTF8.self) } }.joined(separator: "\n")
            return (try? (text + "\n").write(to: url, atomically: true, encoding: .utf8)) != nil
        }

        let theirCorrections = lines(old.appending(path: "corrections.jsonl")).compactMap { try? dec.decode(Correction.self, from: Data($0.utf8)) }
        if !theirCorrections.isEmpty {
            let url = dir.appending(path: "corrections.jsonl")
            let mine = lines(url).compactMap { try? dec.decode(Correction.self, from: Data($0.utf8)) }
            func key(_ c: Correction) -> String { "\(Int(c.date.timeIntervalSince1970))|\(c.original)|\(c.chosen)" }
            let have = Set(mine.map(key))
            let new = theirCorrections.filter { !have.contains(key($0)) }
            if !new.isEmpty, write(Array((mine + new).sorted { $0.date < $1.date }.suffix(Correction.keep)), to: url) {
                done.append("\(new.count) chosen name\(new.count == 1 ? "" : "s")")
            }
        }

        let theirHistory = lines(old.appending(path: "history.jsonl")).compactMap { try? dec.decode(HistoryEntry.self, from: Data($0.utf8)) }
        if !theirHistory.isEmpty {
            let url = dir.appending(path: "history.jsonl")
            let mine = lines(url).compactMap { try? dec.decode(HistoryEntry.self, from: Data($0.utf8)) }
            let have = Set(mine.map(\.id))
            let new = theirHistory.filter { !have.contains($0.id) }
            if !new.isEmpty, write(Array((mine + new).sorted { $0.date < $1.date }.suffix(History.keep)), to: url) {
                done.append("\(new.count) History entr\(new.count == 1 ? "y" : "ies")")
            }
        }
        return done
    }
}

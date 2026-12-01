nonisolated(unsafe) var failures = 0
func expect(_ ok: Bool, _ line: Int = #line) {
    if !ok { failures += 1; print("FAIL main.swift:\(line)") }
}
import Foundation
@testable import NeatlyCore

private func date(_ y: Int, _ m: Int, _ d: Int = 1) -> Date {
    Calendar.current.date(from: DateComponents(year: y, month: m, day: d))!
}

func terms() {
    expect(Style.term(date(2026, 11, 4)) == "fall26")
    expect(Style.term(date(2027, 1, 10)) == "fall26")
    expect(Style.term(date(2026, 3)) == "spring26")
    expect(Style.term(date(2026, 7)) == "summer26")
}

func slugWords() {
    expect(Style.words("Student Transcript") == ["transcript"])
    expect(Style.words("Öğrenci Belgesi — İstanbul") == ["ogrenci", "istanbul"])
}

func kinds() {
    expect(Style.kind(in: "Student Transcript")?.word == "transcript")
    expect(Style.kind(in: "e-Arşiv Fatura")?.word == "invoice")
    expect(Style.kind(in: "Monocular depth estimation") == nil)
}

func issuer() {
    expect(Style.issuer(host: "student.northfield.edu") == "northfield")
    expect(Style.issuer(host: "www.turkiye.gov.tr") == "edevlet")
    expect(Style.issuer(host: "secure.turkcell.com.tr") == "turkcell")
}

func papers() {
    expect(Style.paperName(title: "UniDepth: Universal Monocular Metric Depth Estimation", year: 2024) == "unidepth-depth-estimation-2024")
    expect(Style.paperName(title: "Attention Is All You Need", year: 2017) == "attention-is-all-you-need-2017")
    expect(Style.paperName(title: "High-Resolution Image Synthesis with Latent Diffusion Models", year: 2021) == "high-resolution-image-synthesis-2021")
    expect(Style.paperName(title: "Segment Anything", year: 2023) == "segment-anything-2023")
    expect(Style.paperName(title: "Pride and Prejudice", year: nil) == "pride-and-prejudice")
    expect(Style.paperName(title: "Deep Residual Learning for Image Recognition", year: 2015) == "deep-residual-learning-for-image-recognition-2015")
    expect(Style.paperName(title: "Language Models are Few-Shot Learners", year: 2020) == "language-models-are-few-shot-learners-2020")
}

func isJunk(_ s: String) -> Bool { Decision.junkReason(s) != nil }

func junkNames() {
    expect(isJunk("WhatsApp Image 2026-10-30 at 13.45.29"))
    expect(isJunk("IMG_4009"))
    expect(isJunk("Anfrage-26F04668426"))
    expect(isJunk("7f3a9c2be81d4f0a9b6c"))
    expect(!isJunk("Nimbus deck - Oct 2026"))
    expect(!isJunk("imagenet-results"))
    expect(!isJunk("invoice-turkcell-nov26"))
    expect(isJunk("1234567_2026-11-04_124701"))
    expect(isJunk("1909.00871v3"))
    expect(isJunk("download (3)"))
    expect(!isJunk("transcript-fall26"))
    expect(!isJunk("27oct2026sila_hoca_meet"))
}

func transcriptRule() {
    var e = Evidence(url: URL(fileURLWithPath: "/tmp/1234567_2026-11-04_124701.pdf"))
    e.metadataTitle = "Student Transcript"
    e.sourceURLs = ["https://student.northfield.edu/proxy/Student_Information/main.php"]
    e.date = date(2026, 11, 4)
    expect(Neatly().ruleName(e) == "transcript-fall26")
}

func styleLearning() {
    let work = StyleProfile.learn(names: ["Nimbus AI Model - JKL", "Summit 2026 Side Events - JKL", "Market Map - JKL"])
    expect(work.separator == " " && !work.lowercase && work.suffix == "JKL")
    expect(work.render("invoice-turkcell-nov26") == "Invoice Turkcell Nov 2026 - JKL")
    let school = StyleProfile.learn(names: ["hw1-datalab", "courses-fall26", "CS315-W123", "lec1"])
    expect(school.separator == "-" && school.lowercase && school.suffix == nil)
    expect(StyleProfile.standard.render("cs213-hw2") == "CS213 HW 2")   // the default: Title Case with spaces
}

func period() {
    let c = Calendar.current
    expect(Style.period(in: "Fatura Dönemi: Ekim 2026").map { c.component(.month, from: $0) } == 10)
    expect(Style.period(in: "Tarih: 03.11.2026").map { c.component(.month, from: $0) } == 11)
    expect(Style.courseCode(in: "CS 334 Operating Systems", academicSource: false) == "cs334")
    expect(Style.courseCode(in: "Lufthansa LH1357", academicSource: false) == nil)
    expect(Style.academicItem(in: "Homework 2: Hash Tables") == "hw2")
}

func destinations() {
    let home = FileManager.default.temporaryDirectory.appending(path: "neatly-home-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    for d in ["courses-fall26/cs315", "Work/Companies/Nimbus AI", "Work/Companies/Brightline", "Documents/official"] {
        try? FileManager.default.createDirectory(at: home.appending(path: d), withIntermediateDirectories: true)
    }
    let folders = Destination.index(home: home)
    var e = Evidence(url: URL(fileURLWithPath: "/tmp/x.pdf"))
    expect(Destination.suggest(name: "cs315-syllabus", evidence: e, folders: folders, history: [])?.lastPathComponent == "cs315")
    e.headline = "Nimbus AI - Board Update"; e.bodySnippet = "Nimbus revenue grew. Nimbus hired."
    expect(Destination.suggest(name: "board-update", evidence: e, folders: folders, history: [])?.lastPathComponent == "Nimbus AI")
    e = Evidence(url: URL(fileURLWithPath: "/tmp/y.pdf")); e.bodySnippet = "Harvard Medical School"
    expect(Destination.suggest(name: "research", evidence: e, folders: folders, history: []) == nil)   // no guessing
    // You moved a transcript to Documents/official once → next transcript goes there too.
    let past = Correction(original: "a.pdf", suggested: "transcript-fall26", chosen: "transcript-fall26", via: "rules",
                          source: nil, title: nil, chosenFolder: home.appending(path: "Documents/official").path)
    expect(Destination.suggest(name: "transcript-spring27", evidence: e, folders: folders, history: [past])?.lastPathComponent == "official")
}

/// Few-shot retrieval: a new photo of people from LinkedIn should recall the names you gave similar photos,
/// not your invoices. Auto-saves and "Leave as is" never count as examples.
func examples() {
    // Build machines may not have Apple's embedding model downloaded: nothing to check then.
    guard Embedder.shared.vector("test") != nil else { print("skipped: examples (no embedding model)"); return }
    func c(_ about: String, _ chosen: String, auto: Bool? = nil) -> Correction {
        Correction(original: "x.jpg", suggested: "x", chosen: chosen, via: "model", source: nil, title: nil,
                   auto: auto, context: about)
    }
    let history = [
        c("Photo labels: people, suit, clothing. from media.licdn.com", "egg-001 suit"),
        c("Photo labels: crowd, people, jeans. from media.licdn.com", "egg-001 toplu foto"),
        c("Invoice Hetzner Online GmbH, server rental October 2026", "invoice-hetzner-oct26"),
        c("Photo labels: people, stage, clothing. from media.licdn.com", "never-shown", auto: true),
        c("Photo labels: people, suit. from media.licdn.com", ""),
    ]
    var e = Evidence(url: URL(fileURLWithPath: "/tmp/1794216482652.jpeg"))
    e.labels = ["people", "clothing", "suit"]
    e.sourceURLs = ["https://media.licdn.com/dms/image/abc"]
    let got = Examples.similar(to: e, history: history).map(\.name)
    expect(got.first?.hasPrefix("egg-001") == true)
    expect(!got.contains("never-shown") && !got.contains(""))
    expect(!got.contains("invoice-hetzner-oct26"))
}


/// Papers keep their short name AND what they're about (a friend found "dinov2-2023" too bare).
func paperTopics() {
    expect(Style.paperName(title: "DINOv2: Learning Robust Visual Features without Supervision", year: 2023) == "dinov2-visual-features-2023")
    expect(Style.paperName(title: "UniDepth: Universal Monocular Metric Depth Estimation", year: 2024) == "unidepth-depth-estimation-2024")
    expect(Style.paperName(title: "LoRA: Low-Rank Adaptation of Large Language Models", year: 2021) == "lora-low-rank-adaptation-2021")
    expect(Style.paperName(title: "CLIP: Learning Transferable Visual Models From Natural Language Supervision", year: 2021) == "clip-visual-models-2021")
}

/// Undo goes back one step at a time; all: true goes straight to the first name. Failed moves leave no trace.
func renameSteps() {
    let dir = FileManager.default.temporaryDirectory.appending(path: "neatly-checks-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir.appending(path: "sub"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appending(path: "IMG_1234.png")
    FileManager.default.createFile(atPath: a.path, contents: Data("x".utf8))
    let stamp = FileStamp(a)
    expect(stamp != nil && FileStamp(a) == stamp)
    guard let b = try? Rename.apply(a, to: "first"), let c = try? Rename.apply(b, to: "second", in: dir.appending(path: "sub")) else {
        expect(false); return
    }
    expect(FileStamp(c) == stamp)   // renamed and moved, but still the same file
    let back1 = try? Rename.undo(c)
    expect(back1?.lastPathComponent == "first.png" && back1?.deletingLastPathComponent().lastPathComponent == dir.lastPathComponent)
    let back2 = back1.flatMap { try? Rename.undo($0) }
    expect(back2?.lastPathComponent == "IMG_1234.png")
    expect(back2.map { Rename.originalName($0) == nil } == true)       // nothing left to undo
    // The same path with new content (replaced while the popup was open) is NOT the same file.
    if let x = back2 {
        let before = FileStamp(x)
        try? FileManager.default.removeItem(at: x)
        FileManager.default.createFile(atPath: x.path, contents: Data("other".utf8))
        expect(FileStamp(x) != before)
    }
    // all: true from two steps away
    if let x = back2, let y = try? Rename.apply(x, to: "one"), let z = try? Rename.apply(y, to: "two") {
        expect((try? Rename.undo(z, all: true))??.lastPathComponent == "IMG_1234.png")
    } else { expect(false) }
    // A failed move (target folder can't be created) leaves the file without undo marks.
    let d = dir.appending(path: "IMG_1234.png")
    expect((try? Rename.apply(d, to: "nope", in: URL(fileURLWithPath: "/dev/null/x"))) == nil)
    expect(Rename.originalName(d) == nil)
    // Names are capped by bytes, not letters: 150 "ş" = 300 bytes.
    expect(Rename.clean(String(repeating: "ş", count: 150)).utf8.count <= 200)
}

func qaFixes() {
    // A case-only rename is the same file, not a clash: "Report.txt" → "report.txt", no "-2".
    let dir = FileManager.default.temporaryDirectory.appending(path: "neatly-case-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = dir.appending(path: "Report.txt"); try? Data("x".utf8).write(to: f)
    let done = try? Rename.apply(f, to: "report")
    expect(done?.lastPathComponent == "report.txt")
    expect(((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { !$0.hasPrefix(".") } == ["report.txt"])
    // A renamed screenshot is still a screenshot (↻ another name keeps the screenshot treatment).
    let shot = dir.appending(path: "Screenshot 2026-11-15 at 10.00.00.png"); try? Data("x".utf8).write(to: shot)
    if let renamed = try? Rename.apply(shot, to: "smoky-black-bean-chili") {
        expect(Evidence(url: renamed).isScreenshot)
    } else { expect(false) }
    expect(!Evidence(url: dir.appending(path: "report.txt")).isScreenshot)
    try? FileManager.default.removeItem(at: dir)
}

func screenshotNaming() {
    // Phrases: cut whole "with …" parts, never leave a joining word at the end, keep the place whole.
    expect(Neatly.phrase(["vintage", "red", "car", "with", "red", "balloons"], maxWords: 4, maxLength: 60, keepEnd: []) == "vintage-red-car")
    expect(Neatly.phrase(["white", "bird", "with", "black", "tips", "on"], maxWords: 6, maxLength: 60, keepEnd: []) == "white-bird-with-black-tips")
    expect(Neatly.phrase(["golden", "gate", "bridge", "in", "fog", "in", "san", "francisco"], maxWords: 6, maxLength: 70,
                        keepEnd: ["san", "francisco"]).hasSuffix("in-san-francisco"))
    expect(Neatly.phrase(["cats", "on", "chairs", "in", "istanbul"], maxWords: 5, maxLength: 60, keepEnd: ["istanbul"]) == "cats-on-chairs-in-istanbul")
    // Only kind words = vague; a subject makes it specific.
    expect(Model.isVague("chat reminder") && Model.isVague("weather forecast") && Model.isVague("whatsapp message"))
    expect(!Model.isVague("istanbul weather forecast") && !Model.isVague("coldplay concert ticket"))
    // "your code is 482 913" is not the course IS 482; "IS 482" in capitals is.
    expect(Style.courseCode(in: "Your Instagram verification code is 482 913", academicSource: false) == nil)
    expect(Style.courseCode(in: "IS 482 Information Systems", academicSource: false) == "is482")
    expect(Style.courseCode(in: "CS 331 midterm", academicSource: false) == "cs331")
    // Screen text: the menu bar and desktop icon names are dropped, the window's text is kept.
    let lines: [Extract.Line] = [
        ("Safari  File  Edit", 0.01, CGRect(x: 0.02, y: 0.975, width: 0.2, height: 0.012)),
        ("Fri 14 Nov 16:42", 0.01, CGRect(x: 0.85, y: 0.975, width: 0.1, height: 0.012)),
        ("budget-final-v3.xlsx", 0.01, CGRect(x: 0.93, y: 0.6, width: 0.05, height: 0.01)),
        ("3 bd · 2 ba · Garden", 0.02, CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.02)),
    ]
    let kept = Extract.screenText(lines, width: 2880, height: 1800).map(\.text)
    expect(kept == ["3 bd · 2 ba · Garden"])
    // A photo (no menu-bar strip) keeps its text, even near the edges.
    expect(Extract.screenText([("STOP", 0.1, CGRect(x: 0.95, y: 0.97, width: 0.04, height: 0.02))], width: 4032, height: 3024).count == 1)
    // Listings: size + rent on a picture of a page.
    var e = Evidence(url: URL(fileURLWithPath: "/tmp/Screenshot 2026-11-01 at 10.00.00.png"))
    e.bodySnippet = "$3,100/mo\n3 bd · 2 ba · 1,450 sqft\n42 Linden Ave, Portland, OR"
    expect(Neatly().listingName(e)?.hasPrefix("apartment-3-bed-linden") == true)
    e.bodySnippet = "Serves 2. Bake for 20 minutes."
    expect(Neatly().listingName(e) == nil)
    expect(e.isScreenshot && !Evidence(url: URL(fileURLWithPath: "/tmp/IMG_1234.JPG")).isScreenshot)
}

func softTextAndCasing() {
    // Fast OCR of a slide in a video call: garbled → the accurate reader runs too.
    expect(Extract.garbledShare(["Compl8te th8 nevv prcAJucL tinish kw htres ond IKWe four", "A5set & Portfol•o Plannlng Tools",
                                 "QteupaDcy S T•Thgnt Rl*k", "Op•ratlng Cort Rev•ew"]) >= 0.15)
    expect(Extract.garbledShare(["Raising $2m to finish the app and grow school sales", "BrightPath by Lumora",
                                 "Part II: GPS Tools", "Lesson & Homework Planning Tools", "iPhone 4K CS331"]) < 0.15)
    // Brand names and acronyms keep the file's spelling; a heading in capitals doesn't make acronyms.
    let c = StyleProfile.casing(in: ["STUDY TOOLS\nPart II: GPS Tools\nBrightPath by Lumora"])
    expect(c["gps"] == "GPS" && c["ii"] == "II" && c["brightpath"] == "BrightPath" && c["study"] == nil && c["tools"] == nil)
    var p = StyleProfile(); p.separator = " "; p.lowercase = false
    expect(p.render("brightpath-contact-list", casing: c) == "BrightPath Contact List")
}

func learningFromAnswers() {
    // Sites: any subdomain is the same site; country domains keep their second level.
    expect(Habits.site("lms2026f.northfield.edu") == "northfield.edu" && Habits.site("lms.example.edu.tr") == "example.edu.tr")
    expect(Habits.site("files.slack.com") == "slack.com" && Habits.site("www.ticaretsicil.gov.tr") == "ticaretsicil.gov.tr")
    expect(Habits.site("x.com") == "x.com" && Habits.site(nil) == "-" && Habits.site("192.168.1.20") == "192.168.1.20")
    expect(Habits.kind(of: "a.PDF") == "pdf" && Habits.kind(of: "b.xlsx") == "sheet" && Habits.kind(of: "c") == "other")

    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func c(_ i: Int, _ chosen: String?, host: String = "secure.turkcell.com.tr", file: String? = nil, auto: Bool = false,
           quiet: Bool = false, folder: (String, String?)? = nil) -> Correction {
        let f = file ?? "fatura\(i).pdf"
        var x = Correction(original: f, suggested: "invoice-\(i)", chosen: chosen ?? "invoice-\(i)", via: "rules[source]",
                           source: host, title: nil, suggestedFolder: folder?.0, chosenFolder: folder?.1,
                           auto: auto ? true : nil, quiet: quiet ? true : nil)
        x.date = t0.addingTimeInterval(Double(i) * 60)
        return x
    }
    let yes5 = (0..<5).map { c($0, nil) }
    // Five times yes, unchanged → no popup next time; four isn't enough.
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5) == .renameQuietly)
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: Array(yes5.prefix(4))) == .ask)
    // Another site, or another kind of file, is another question.
    expect(Habits.plan(host: "example.com", file: "x.pdf", folderIdea: false, log: yes5) == .ask)
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.zip", folderIdea: false, log: yes5) == .ask)
    // One recent edit brings the popup back.
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5 + [c(9, "my-name")]) == .ask)
    // Renamed in Finder later = an edit too.
    let renamedLater = Correction(original: "fatura4.pdf", suggested: "invoice-4", chosen: "turkcell-nov", via: "later",
                                  source: "secure.turkcell.com.tr", title: nil, later: true)
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5 + [renamedLater]) == .ask)
    // Moving it too only if you kept the suggested folder lately.
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: true, log: yes5) == .ask)
    let moved = (0..<5).map { c($0, nil, folder: ("/f", "/f")) }
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: true, log: moved) == .renameQuietly)
    // Always "Leave as is" → stop suggesting.
    let left = (0..<5).map { c($0, "") }
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: left) == .leaveQuietly)
    // Auto-saves (nobody looked) don't count as answers.
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false,
                       log: (0..<5).map { c($0, nil, auto: true) }) == .ask)
    // Handled quietly 7 times in a row → ask once anyway.
    let quiet7 = (10..<17).map { c($0, nil, auto: true, quiet: true) }
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5 + quiet7) == .ask)
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5 + quiet7.prefix(6)) == .renameQuietly)
    // Undoing a quiet rename → popup again.
    let undo = Correction(original: "fatura10.pdf", suggested: "invoice-10", chosen: "", via: "undo",
                          source: "secure.turkcell.com.tr", title: nil, later: true)
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5 + [quiet7[0], undo]) == .ask)
    // "Ask again": only answers after it count.
    let s = Habits.situation(host: "secure.turkcell.com.tr", file: "x.pdf")
    expect(s == "turkcell.com.tr pdf")
    expect(Habits.plan(host: "secure.turkcell.com.tr", file: "x.pdf", folderIdea: false, log: yes5,
                       askAgain: [s: t0.addingTimeInterval(150)]) == .ask)
    // Screenshots and the review window are other questions.
    let shots = (0..<5).map { i -> Correction in var x = c(i, nil, host: "", file: "Screenshot \(i).png"); x.source = nil; x.shot = true; return x }
    expect(Habits.all(log: shots).isEmpty)
    expect(Habits.all(log: yes5).first.map { $0.yes == 5 && $0.plan == .renameQuietly && $0.label == "PDFs from turkcell.com.tr" } == true)
}

func bugHunt20261130() {
    // Folder memory works in every style: "Turkcell Invoice Nov 2026" and "2026-11-30 Invoice" start with "invoice".
    let tc = Correction(original: "a.pdf", suggested: "Invoice Turkcell Nov 2026", chosen: "x", via: "m", source: nil, title: nil)
    expect(tc.suggestedFirstWord == "invoice")
    let dated = Correction(original: "a.pdf", suggested: "2026-11-30 Invoice Turkcell", chosen: "x", via: "m", source: nil, title: nil)
    expect(dated.suggestedFirstWord == "invoice")
    var withStem = dated; withStem.stem = "cs331-midterm1"
    expect(withStem.suggestedFirstWord == "cs331")
    // Years, months, terms and generic words don't tell folders apart.
    for w in ["2026", "fall26", "nov2026", "courses", "work", "q3", "november"] { expect(!Destination.distinctive(w)) }
    for w in ["nimbus", "cs331", "turkcell", "taxes"] { expect(Destination.distinctive(w)) }
    // A folder that's gone since the index was built isn't suggested.
    expect(Destination.stillThere(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == nil)
    expect(Destination.stillThere(URL(fileURLWithPath: NSTemporaryDirectory())) != nil)
    // Shared sites: no rules across their subdomains, their own host as the situation.
    expect(Habits.isShared("mail.google.com") && Habits.isShared("files.slack.com") && Habits.isShared("webmail.northfield.edu"))
    expect(!Habits.isShared("lms2026f.northfield.edu") && !Habits.isShared("www.turkcell.com.tr"))
    expect(Habits.situation(host: "mail.google.com", file: "a.pdf") == "mail.google.com pdf")
    let rules = ["lms2025f.northfield.edu": "/c", "mail.google.com": "/m"]
    expect(Habits.rule(for: "lms2026f.northfield.edu", in: rules) == "/c")
    expect(Habits.rule(for: "mail.google.com", in: rules) == "/m" && Habits.rule(for: "drive.google.com", in: rules) == nil)
    // Quiet moves never happen for shared sites.
    let yes = (0..<5).map { i -> Correction in
        var c = Correction(original: "f\(i).pdf", suggested: "n\(i)", chosen: "n\(i)", via: "m", source: "mail.google.com", title: nil,
                           suggestedFolder: "/f", chosenFolder: "/f")
        c.date = Date(timeIntervalSince1970: 1_800_000_000 + Double(i)); return c
    }
    expect(Habits.plan(host: "mail.google.com", file: "x.pdf", folderIdea: true, log: yes) == .ask)
    expect(Habits.plan(host: "mail.google.com", file: "x.pdf", folderIdea: false, log: yes) == .renameQuietly)
    // Title Case: course codes in capitals, but not months, terms or device names.
    var t = StyleProfile(); t.separator = "-"; t.lowercase = false
    expect(t.render("transcript-fall26") == "Transcript-Fall26" && t.render("cs331-notes") == "CS331-Notes")
    expect(t.render("ipad13-receipt") == "Ipad13-Receipt")
    // A suffix is initials, not "CV" or "II".
    expect(StyleProfile.learn(names: ["Google CV", "Meta CV", "Apple CV"]).suffix == nil)
    expect(StyleProfile.learn(names: ["Calculus II", "Physics II", "Chemistry II"]).suffix == nil)
    expect(StyleProfile.learn(names: ["Nimbus Model - JKL", "Deck - JKL", "Notes"]).suffix == "JKL")
}

func recentWords() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func c(_ min: Double, _ suggested: String, _ chosen: String, file: String = "IMG.jpg", tag: String? = nil, shot: Bool? = nil) -> Correction {
        var x = Correction(original: file, suggested: suggested, chosen: chosen, via: "model", source: nil, title: nil, shot: shot)
        x.date = now.addingTimeInterval(-min * 60); x.tag = tag; return x
    }
    // Three event photos in a row started with "expo-07".
    let photos = [c(30, "suit-clothing", "expo-07"), c(20, "crowd-clothing-jeans", "expo-07 crowd photo"),
                  c(10, "robot-arm", "expo-07 robot-arm")]
    expect(Lessons.recentTag(group: "image", now: now, log: photos) == ["expo", "07"])
    // Not for screenshots or PDFs, and not after a few hours.
    expect(Lessons.recentTag(group: "shot", now: now, log: photos) == nil)
    expect(Lessons.recentTag(group: "pdf", now: now, log: photos) == nil)
    expect(Lessons.recentTag(group: "image", now: now.addingTimeInterval(4 * 3600), log: photos) == nil)
    // One edit isn't a habit; removing the words once stops it.
    expect(Lessons.recentTag(group: "image", now: now, log: [photos[2]]) == nil)
    expect(Lessons.recentTag(group: "image", now: now, log: photos + [c(5, "expo-07-stage", "stage")]) == nil)
    // Keeping the words neatly offered keeps them going.
    expect(Lessons.recentTag(group: "image", now: now, log: photos + [c(5, "expo-07-stage", "expo-07-stage", tag: "expo-07")]) == ["expo", "07"])
    // Right the first time: unchanged names out of all offered.
    let yes = c(1, "a", "a", file: "x.pdf"), edit = c(1, "b", "c", file: "y.pdf")
    expect(Lessons.rightFirstTime(log: [yes, edit], until: now) == (1, 2))
}

func arxivPolite() {
    // At most one arXiv request every 3 seconds, however many files ask at once.
    let t = Date(timeIntervalSinceNow: 3600)   // a fresh moment, after any slot taken earlier
    let waits = (0..<3).map { _ in Papers.waitForSlot(now: t) }
    expect(waits[0] == 0 && abs(waits[1] - 3) < 0.001 && abs(waits[2] - 6) < 0.001)
}

func generalNames() {
    // A name that only says what kind of file it is gets a specific one; anything more is yours.
    for n in ["transcript", "transcript (1)", "syllabus", "Boarding Pass", "resume", "cover letter"] { expect(Decision.generalName(n) != nil) }
    for n in ["transcript-fall26", "Lufthansa Ticket", "hw3", "report v2", "Thesis Draft v2", "Anna CV", "budget_2027",
              "report final", "Quarterly Report 2026", "Copy of Project Plan"] { expect(Decision.generalName(n) == nil) }
    let u = URL(fileURLWithPath: "/nonexistent-neatly/transcript.pdf")
    expect(Decision.make(for: u).shouldRename && !Decision.make(for: u, general: false).shouldRename)
}

for t in [generalNames, arxivPolite, recentWords, bugHunt20261130, learningFromAnswers, softTextAndCasing, qaFixes, screenshotNaming, renameSteps, paperTopics, examples, destinations, styleLearning, period, terms, slugWords, kinds, issuer, papers, junkNames, transcriptRule] { t() }
print(failures == 0 ? "all checks passed" : "\(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)

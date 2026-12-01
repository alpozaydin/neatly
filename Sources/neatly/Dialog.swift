import AVFoundation
import AppKit
import NeatlyCore
import SwiftUI
import QuickLookThumbnailing

/// The download popup: a picture of the file, the suggested name (editable), where it goes, and Save.
/// If nobody answers, the new name is kept but the file stays in Downloads (unless one of your rules says
/// where it goes), so agents and scripts never wait on a click and nothing disappears into a folder unseen.
/// With "Keep Original" chosen in the window (`leave`), no answer means no change at all, rules included.
/// A download whose name is already good (`moveOnly`) keeps it: the popup only offers the folder.
/// It never takes the keyboard: whatever you're typing elsewhere stays there until you click the popup.
/// Hovering or typing stops the countdown.
///
/// Answers with one line: "save\t<name>\t<folder path, empty = Downloads>\t<auto|user|picked>", "keep", "trash" or "none".
@MainActor
final class DialogModel: ObservableObject {
    @Published var name: String
    @Published var folder: URL?
    @Published var remaining: Int
    @Published var counting: Bool
    @Published var thumbnail: NSImage?
    var picked = false       // the folder was chosen in the folder picker: the person's own choice, anywhere they can write
    var forPicture = false   // test pictures: text fields can't be drawn off screen
    let file: String
    let duplicate: URL?      // the same file you already have
    let pinned: Bool         // the folder comes from one of your rules: it's used even when nobody answers
    let leave: Bool          // nobody answers → change nothing (instead of keeping the new name)
    let moveOnly: Bool       // the name is already good: only the folder is offered
    init(file: String, name: String, folder: URL?, seconds: Int, duplicate: URL?, pinned: Bool, leave: Bool = false,
         moveOnly: Bool = false) {
        self.file = file; self.name = name; self.folder = folder; self.remaining = seconds
        self.counting = seconds > 0; self.duplicate = duplicate; self.pinned = pinned; self.leave = leave
        self.moveOnly = moveOnly
    }
}

@MainActor
final class CountdownDialog: NSObject {
    /// Can take typing once you click it, without bringing neatly (or anything) to the front before that.
    final class Panel: NSPanel { override var canBecomeKey: Bool { true } }

    let model: DialogModel
    let panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 10),
                      styleMask: [.titled, .closable, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    var timer: Timer?

    init(file: String, name: String, folder: URL?, seconds: Int, path: URL? = nil, duplicate: URL? = nil, pinned: Bool = false,
         leave: Bool = false, moveOnly: Bool = false) {
        model = DialogModel(file: file, name: name, folder: folder, seconds: seconds, duplicate: duplicate, pinned: pinned,
                            leave: leave, moveOnly: moveOnly)
        super.init()
        let view = DialogView(model: model, save: { [weak self] in self?.saveNow(auto: false) },
                              keep: { [weak self] in self?.finish("keep") },
                              trash: { [weak self] in self?.finish("trash") },
                              choose: { [weak self] in self?.chooseFolder() },
                              pause: { [weak self] in self?.pause() },
                              renameOnly: { [weak self] in self?.renameOnlyNow() },
                              hover: { [weak self] in self?.hover($0) })
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        let size = host.fittingSize
        panel.setContentSize(size)
        placeTopRight(panel, size: size)   // top-right, like a notification: out of the way of your work
        if let path { loadThumbnail(path) }
        NotificationCenter.default.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: panel)
    }

    func loadThumbnail(_ url: URL) {
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 64, height: 64), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self] rep, _ in
            guard let img = rep?.nsImage else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.model.thumbnail = img } }
        }
    }

    /// Inside neatly: the answer goes here (no extra process). On its own (`neatly dialog`): print it and exit.
    var onFinish: (String) -> Void = { print($0); fflush(stdout); exit(0) }
    private var finished = false

    func run() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        present()
        NSApp.run()
        exit(0)
    }

    /// Show it and start the countdown. No activating, no key window: the app you're in keeps the keyboard.
    func present() {
        if !headless { panel.orderFrontRegardless() }
        if model.counting { startCountdown() }
        uiTest()
    }

    func startCountdown() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                self.model.remaining -= 1
                if self.model.remaining <= 0 { self.timeUp() }
            }
        }
        RunLoop.main.add(t, forMode: .common)   // keeps counting while a menu or an alert is open
        timer = t
    }

    /// NEATLY_UI_TEST="dialog:save" | "dialog:edit:<name>" | "dialog:place:<folder>" | "dialog:keep" | "dialog:trash"
    /// | "dialog:wait" (let the countdown run) | "dialog:snapshot=<png>" (draw it, then let the countdown run)
    /// | "dialog:choose-save" (open the folder picker, then Save in the popup; shows on screen, not for headless runs).
    func uiTest() {
        guard let t = ProcessInfo.processInfo.environment["NEATLY_UI_TEST"], t.hasPrefix("dialog:") else { return }
        let step = String(t.dropFirst(7))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if step == "save" { self.saveNow(auto: false) }
            if step == "keep" { self.finish("keep") }
            if step == "renameonly" { self.renameOnlyNow() }
            if step == "trash" { self.finish(self.model.duplicate != nil ? "trash" : "keep") }
            if step.hasPrefix("edit:") { self.model.name = String(step.dropFirst(5)); self.pause(); self.saveNow(auto: false) }
            if step.hasPrefix("place:") { self.picked(URL(fileURLWithPath: String(step.dropFirst(6)))) }   // as if picked in the picker
            if step.hasPrefix("snapshot=") { self.snapshot(String(step.dropFirst(9))) }
            if step == "choose-save" { self.chooseThenSave() }
        }
    }

    /// Test: open the folder picker, then press Save in the popup. The picker must go away with the popup.
    func chooseThenSave() {
        chooseFolder()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            let shown = self.panel.attachedSheet != nil
            let done = self.onFinish
            self.onFinish = { line in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    let left = self.panel.attachedSheet != nil || NSApp.windows.contains { $0 is NSSavePanel && $0.isVisible }
                    print("dialog: picker shown \(shown), still open after save \(left)")
                    done(line)
                }
            }
            self.saveNow(auto: false)
        }
    }

    func snapshot(_ path: String) {
        model.forPicture = true
        defer { model.forPicture = false }
        for (scheme, suffix) in [(ColorScheme.light, ""), (.dark, "-dark")] {
            let r = ImageRenderer(content: DialogView(model: model, save: {}, keep: {}, trash: {}, choose: {}, pause: {})
                .environment(\.colorScheme, scheme).background(look.window))
            r.scale = 2
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { continue }
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: suffix.isEmpty ? path : path.replacingOccurrences(of: ".png", with: "\(suffix).png")))
        }
        print("dialog: snapshot \(path)")
    }

    /// The person is here: let them take their time.
    func pause() {
        timer?.invalidate(); timer = nil
        model.counting = false
    }

    /// The pointer is over the popup: hold the countdown. It goes on when the pointer leaves, unless you did
    /// something (typed, picked a folder): passing over it on the way to the menu bar mustn't keep it up forever.
    func hover(_ inside: Bool) {
        guard model.counting else { return }
        if inside { timer?.invalidate(); timer = nil }
        else if timer == nil { model.remaining = max(model.remaining, 5); startCountdown() }
    }

    func finish(_ line: String) {
        guard !finished else { return }
        finished = true
        timer?.invalidate(); timer = nil
        NotificationCenter.default.removeObserver(self)
        if let picker = panel.attachedSheet { panel.endSheet(picker) }   // the folder picker goes with the popup
        panel.orderOut(nil)
        let done = onFinish
        onFinish = { _ in }   // it holds this popup: let go, or every popup stays in memory
        done(line)
    }

    /// The countdown ran out: keep the new name, or change nothing if that's what you chose.
    func timeUp() { if model.leave { finish("none") } else { saveNow(auto: true) } }

    /// "Rename Only": the new name, and the file stays in Downloads.
    func renameOnlyNow() { model.folder = nil; model.picked = false; saveNow(auto: false) }

    /// auto = the countdown ran out: nobody looked, so this mustn't be read as "the person agreed".
    func saveNow(auto: Bool) {
        let name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { finish("none"); return }
        finish("save\t\(name)\t\(model.folder?.path ?? "")\t\(auto ? "auto" : model.picked ? "picked" : "user")")
    }

    @objc func closed() { finish("none") }

    func chooseFolder() {
        pause()
        pickFolder(on: panel, prompt: "Save Here", message: "Save “\(model.name)” in:", from: model.folder) { [weak self] url in
            self?.picked(url)
        }
    }

    /// "Save Here" in the picker means save there now, like the button says.
    func picked(_ url: URL) {
        model.folder = url
        model.picked = true
        saveNow(auto: false)
    }
}

/// The folder picker, as a sheet on the popup. Like the popup, it shows on the desktop you're looking at, even over
/// a full-screen app; there's only ever one; and it goes away with the popup. (A separate picker window could open on
/// another desktop, and clicking Choose Folder… again opened a second picker that stayed after the first one saved.)
/// macOS slides the popup aside while the picker is open if it would go off screen, and puts it back after.
@MainActor func pickFolder(on window: NSWindow, prompt: String, message: String, from start: URL?,
                           _ done: @escaping (URL) -> Void) {
    guard window.attachedSheet == nil else { return }
    let open = NSOpenPanel()
    open.canChooseDirectories = true
    open.canChooseFiles = false
    open.canCreateDirectories = true
    open.prompt = prompt
    open.message = message
    open.directoryURL = start ?? Home.real
    let before = NSWorkspace.shared.frontmostApplication
    NSApp.activate()   // you clicked Choose Folder…: now it's fine to come forward, so the picker gets the keyboard
    // Only this popup waits: everything else in neatly (other downloads, screenshots, the menu) keeps running.
    open.beginSheetModal(for: window) { r in
        // Back to the app you were in, so your typing goes there again (neatly came forward only for the picker).
        if let before, before != NSRunningApplication.current { before.activate() }
        guard r == .OK, let url = open.url else { return }
        MainActor.assumeIsolated {
            FolderAccess.remember(url)   // App Store version, outside your home folder: still allowed after a restart
            done(url)
        }
    }
}

struct DialogView: View {
    @ObservedObject var model: DialogModel
    let save: () -> Void, keep: () -> Void, trash: () -> Void, choose: () -> Void, pause: () -> Void
    var renameOnly: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Group {
                    if let t = model.thumbnail { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit) }
                    else { Image(systemName: "doc").font(.system(size: 24, weight: .light)).foregroundStyle(look.glyph) }
                }
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.moveOnly ? "New download · name looks good" : "New download")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(model.file).font(.callout).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if !model.moveOnly { VStack(alignment: .leading, spacing: 6) {
                Text("Name").font(.caption).foregroundStyle(.secondary)
                Group {
                    if model.forPicture { Text(model.name).frame(maxWidth: .infinity, alignment: .leading) }
                    else { TextField("Type a name", text: $model.name).textFieldStyle(.plain) }
                }.font(.system(size: 17, weight: .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: look.control, style: .continuous).fill(look.field))
                    .onChange(of: model.name) { _, _ in pause() }
                    .accessibilityLabel("New name")
            } }
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(look.glyph).accessibilityHidden(true)
                Text(model.folder == nil ? "Stays in" : "Move to").foregroundStyle(.secondary)
                Text(model.folder.map { shortFolder($0) } ?? "Downloads").lineLimit(1).truncationMode(.head)
                    .font(.body.weight(.semibold))
                    .accessibilityLabel("Goes to \(model.folder.map { shortFolder($0) } ?? "Downloads")")
                if model.pinned { Text("your rule").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Choose Folder…", action: choose).buttonStyle(.plain).foregroundStyle(look.link).font(.callout.weight(.medium))
            }
            if let twin = model.duplicate {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.doc").foregroundStyle(look.warn).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("You already have this file").font(.callout.weight(.semibold))
                        // The file's name in full, then where it is: that's what you need before trashing this one.
                        Text("Same content: \(twin.lastPathComponent) · in \(twin.deletingLastPathComponent().lastPathComponent)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Trash This Download", action: trash).buttonStyle(.plain).foregroundStyle(look.warn).font(.callout.weight(.semibold))
                }
                .padding(10).warnBox()
            }
            // What happens if you don't answer is always one of the buttons below, named by its label.
            if !status.isEmpty {
                Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if model.moveOnly && model.folder == nil {   // good name, nowhere to move it: only the duplicate question
                    Pill(title: "Keep Both", primary: true, action: keep).keyboardShortcut(.defaultAction)
                } else if model.moveOnly {
                    Pill(title: "Keep in Downloads", primary: false, action: keep).keyboardShortcut(.cancelAction)
                    Pill(title: "Move", primary: true, action: save).keyboardShortcut(.defaultAction)
                } else {
                    Pill(title: "Keep Original", primary: false, action: keep).keyboardShortcut(.cancelAction)
                    if model.folder != nil { Pill(title: "Rename Only", primary: false, action: renameOnly) }
                    Pill(title: model.folder == nil ? "Rename" : "Rename & Move", primary: true, action: save)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 18)
        .frame(width: 440)
        .background(look.window)
        .onHover { hover($0) }
    }

    /// "If you don't answer in 5 s: Rename Only": names the button that the countdown presses.
    var status: String {
        guard model.counting else { return "" }
        let s = "If you don't answer in \(max(model.remaining, 0)) s: "
        if model.moveOnly {
            if model.folder == nil { return s + "Keep Both" }
            return s + (model.pinned && !model.leave ? "Move (your rule)" : "Keep in Downloads")
        }
        if model.leave { return s + "Keep Original" }
        if model.pinned { return s + "Rename & Move (your rule)" }
        return s + (model.folder == nil ? "Rename" : "Rename Only") + (model.duplicate != nil ? ", both copies kept" : "")
    }
}

/// NEATLY_HEADLESS=1 (tests): windows are built and their buttons pressed by code, but nothing is ever shown
/// on screen and nothing takes focus.
let headless = ProcessInfo.processInfo.environment["NEATLY_HEADLESS"] != nil

/// "courses-fall26 › cs491", or "Downloads" for none.
func shortFolder(_ url: URL?) -> String {
    guard let url else { return "Downloads" }
    return url.pathComponents.suffix(2).joined(separator: " › ")
}

/// neatly dialog <seconds> <file> <name> [folder path]
@MainActor func runDialog(_ a: [String]) -> Never {
    guard a.count >= 3, let seconds = Int(a[0]) else { print("none"); exit(1) }
    let folder = a.count > 3 && !a[3].isEmpty ? URL(fileURLWithPath: a[3]) : nil
    CountdownDialog(file: a[1], name: a[2], folder: folder, seconds: seconds).run()
}

/// The screenshot pill: a small panel under the menu bar — thumbnail, the new name, ↻ and Undo.
/// It never steals focus: you keep typing while it shows. Click the name to change it (Return saves),
/// ↻ asks for a different name, Undo puts the original back. Hovering keeps it open.
/// Prints "ok", "undo", "redo" or "rename\t<name>".
@MainActor
final class Toast: NSObject, NSTextFieldDelegate {
    /// Borderless panels can't take keyboard input by default; this one can, so the name is editable.
    final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

    let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 60),
                         styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    let field = NSTextField()
    let original: String
    var remaining: Int
    var timer: Timer?

    init(name: String, file: URL, seconds: Int, redo allowRedo: Bool = true, editable: Bool = true) {
        original = name
        remaining = seconds
        super.init()
        let fx = NSVisualEffectView()
        fx.material = .hudWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true

        let thumb = NSImageView()
        thumb.image = NSImage(contentsOf: file) ?? videoFrame(file)   // a screen recording: its first frame
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.widthAnchor.constraint(equalToConstant: 52).isActive = true
        thumb.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let spark = NSTextField(labelWithString: "✦")
        field.stringValue = name
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingMiddle
        field.delegate = self
        field.target = self
        field.action = #selector(commit)
        field.toolTip = "Click to change the name, Return to save"
        if !editable { field.isEditable = false; field.isSelectable = false; field.toolTip = nil }
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        let redo = NSButton(title: "↻", target: self, action: #selector(another))
        redo.bezelStyle = .rounded
        redo.toolTip = "Another name"
        redo.setAccessibilityLabel("Suggest another name")
        redo.isHidden = !allowRedo
        let undo = NSButton(title: "Undo", target: self, action: #selector(undoRename))
        undo.setAccessibilityLabel("Undo: put the old name back")
        field.setAccessibilityLabel("New name")
        undo.bezelStyle = .rounded
        undo.bezelColor = .controlAccentColor

        let row = NSStackView(views: [thumb, spark, field, redo, undo])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(row)
        NSLayoutConstraint.activate([row.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
                                     row.topAnchor.constraint(equalTo: fx.topAnchor),
                                     row.bottomAnchor.constraint(equalTo: fx.bottomAnchor)])
        panel.contentView = fx
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        let size = NSSize(width: min(480, max(340, row.fittingSize.width)), height: 56)
        panel.setContentSize(size)
        placeTopRight(panel, size: size)   // top-right, like a notification: out of the way of your work
        fx.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                          owner: self, userInfo: nil))
        NotificationCenter.default.addObserver(self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification,
                                               object: panel)
    }

    var onFinish: (String) -> Void = { print($0); fflush(stdout); exit(0) }
    private var finished = false

    func run() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        present()
        NSApp.run()
        exit(0)
    }

    func present() {
        if !headless { panel.orderFrontRegardless() }
        panel.makeFirstResponder(nil)   // nothing selected, no keyboard focus until you click the name
        startTimer()
        uiTest()
    }

    func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { self.remaining -= 1; if self.remaining <= 0 { self.commit() } }
        }
        RunLoop.main.add(t, forMode: .common)   // keeps counting while a menu or an alert is open
        timer = t
    }

    /// You clicked into the name (or typed): no countdown while it has the cursor, even if the pointer leaves.
    var editing: Bool { editingNow || panel.firstResponder is NSTextView }
    var editingNow = false
    @objc func mouseEntered(_ event: NSEvent) { timer?.invalidate(); timer = nil }
    @objc func mouseExited(_ event: NSEvent) { if !editing { remaining = max(remaining, 2); startTimer() } }
    func controlTextDidBeginEditing(_ obj: Notification) { editingNow = true; timer?.invalidate(); timer = nil }
    /// You clicked somewhere else (another app) without Return: the countdown goes on and then keeps what you typed,
    /// instead of the pill staying up forever (and holding up the next screenshot).
    @objc func resignedKey() {
        editingNow = false
        guard !finished else { return }
        remaining = max(remaining, 4); startTimer()
    }
    /// Esc while typing: put the name back as it was and let the pill go on.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        field.stringValue = original
        editingNow = false
        panel.makeFirstResponder(nil)
        remaining = max(remaining, 3); startTimer()
        return true
    }

    /// Return in the field, or time is up: keep the name as it is now.
    @objc func commit() {
        let typed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        finish(typed.isEmpty || typed == original ? "ok" : "rename\t" + typed)
    }
    @objc func another() { finish("redo") }
    @objc func undoRename() { finish("undo") }

    func finish(_ line: String) {
        guard !finished else { return }
        finished = true
        timer?.invalidate(); timer = nil
        NotificationCenter.default.removeObserver(self)
        panel.orderOut(nil)
        let done = onFinish
        onFinish = { _ in }   // it holds this pill: let go, or every pill stays in memory
        done(line)
    }

    /// NEATLY_UI_TEST="edit:new name" | "redo" | "undo" | "toast:snapshot=<png>": press the buttons by code, to test
    /// the whole path (or draw the pill, for pictures of it).
    func uiTest() {
        guard let t = ProcessInfo.processInfo.environment["NEATLY_UI_TEST"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if t.hasPrefix("toast:snapshot="), let v = self.panel.contentView,
               let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2),
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                rep.size = v.bounds.size   // drawn at 2×, like a Retina screen
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(t.dropFirst(15))))
                print("toast: snapshot")
            }
            if t.hasPrefix("edit:") { self.field.stringValue = String(t.dropFirst(5)); self.commit() }
            if t == "redo" { self.another() }
            if t == "undo" { self.undoRename() }
        }
    }
}

/// neatly toast <seconds> <new name> <file path>
@MainActor func runToast(_ a: [String]) -> Never {
    guard a.count >= 3, let seconds = Int(a[0]) else { print("ok"); exit(1) }
    Toast(name: a[1], file: URL(fileURLWithPath: a[2]), seconds: max(seconds, 3)).run()
}

/// Popups and pills shown inside neatly itself: no extra program to start (that cost ~235 ms each time).
@MainActor
enum InApp {
    private static var open: [NSObject] = []   // keep each window alive until it answers
    /// Something is on screen (a popup or a pill): don't restart for an update now.
    static var busy: Bool { !open.isEmpty }
    static func keep(_ o: NSObject) { open.append(o) }
    static func release(_ o: NSObject) { open.removeAll { $0 === o } }

    static func ask(file: String, suggestion: String, folder: URL?, seconds: Int, path: URL? = nil,
                    duplicate: URL? = nil, pinned: Bool = false, leave: Bool = false, moveOnly: Bool = false) async -> String {
        await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            let d = CountdownDialog(file: file, name: suggestion, folder: folder, seconds: seconds, path: path,
                                    duplicate: duplicate, pinned: pinned, leave: leave, moveOnly: moveOnly)
            open.append(d)
            d.onFinish = { line in open.removeAll { $0 === d }; c.resume(returning: line) }
            d.present()
        }
    }

    static func pill(name: String, file: URL, seconds: Int, redo: Bool = true, editable: Bool = true) async -> String {
        await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            let t = Toast(name: name, file: file, seconds: max(seconds, 3), redo: redo, editable: editable)
            open.append(t)
            t.onFinish = { line in open.removeAll { $0 === t }; c.resume(returning: line) }
            t.present()
        }
    }
}

/// Top-right, just under the menu bar, like a notification, and below any neatly popup or pill already showing
/// there: a pill must never cover a popup's header (which file it is) or another pill's Undo.
@MainActor func placeTopRight(_ panel: NSWindow, size: NSSize) {
    guard let main = NSScreen.main else { return }
    let screen = main.visibleFrame
    let shown = NSApp.windows.filter {
        $0 !== panel && $0.isVisible && $0 is NSPanel && !$0.isSheet && $0.frame.intersects(main.frame)   // this display only
            && $0.frame.maxX > screen.maxX - 520
            && $0.frame.minY < screen.maxY && $0.frame.minY > screen.midY
    }
    var top = screen.maxY - 10
    if let lowest = shown.map(\.frame.minY).min() { top = min(top, lowest - 8) }
    if top - size.height < screen.minY { top = screen.maxY - 10 }   // no room left: overlap rather than go off screen
    panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 16, y: top - size.height))
}

/// Pills that report something already done (a download saved while you were away) wait their turn,
/// one after another, without holding up the next download.
@MainActor
enum Pills {
    private static var tail: Task<Void, Never>?
    static func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let before = tail
        tail = Task { @MainActor in await before?.value; await work() }
    }
}

/// A short message under the menu bar ("Put back 3 names."), gone after a few seconds. Never takes focus.
@MainActor
enum Notice {
    static func show(_ text: String, icon: String = "checkmark.circle.fill") {
        print("notice: \(text)")
        guard !headless else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let view = HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(look.accent)
            Text(text).font(.callout.weight(.medium)).lineLimit(2).truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 420, alignment: .leading)   // a 200-character file name mustn't push it off the screen
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(Capsule().fill(.regularMaterial))
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let size = host.fittingSize
        panel.setContentSize(size)
        placeTopRight(panel, size: size)   // top-right, like a notification: out of the way of your work
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { panel.orderOut(nil) }
    }
}

/// The first frame of a video (screen recordings in the pill), small.
func videoFrame(_ url: URL) -> NSImage? {
    let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    g.appliesPreferredTrackTransform = true
    g.maximumSize = CGSize(width: 208, height: 144)
    guard let cg = try? g.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil) else { return nil }
    return NSImage(cgImage: cg, size: .zero)
}

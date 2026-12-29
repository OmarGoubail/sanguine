import AppKit
import CryptoKit
import SanguineCore

/// Verification driver, active only when `SANGUINE_SCRIPT` names a file. One command per line:
///   window W H | import PATH | openfirst | open N | next | back | key CHAR | click X Y (fraction of the spread)
///   note X Y R (page points, R=1 for the right page) | theme NAME | panel | wait SECONDS | snap PATH | log PATH | quit
/// `log` appends the reader's page state as one JSON line, for checks that compare runs.
enum Script {
    @MainActor
    static func run(path: String, model: AppModel) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            for line in lines {
                let a = line.split(separator: " ", maxSplits: 3).map(String.init)
                switch a[0] {
                case "window":
                    for w in NSApp.windows { debug("window list: \(type(of: w)) \(w.frame) visible \(w.isVisible) main \(w.canBecomeMain) \(w.identifier?.rawValue ?? "-")") }
                    if let w = mainWindow(), let W = Double(a[1]), let H = Double(a[2]) {
                        NSApp.activate(ignoringOtherApps: true)
                        w.makeKeyAndOrderFront(nil)
                        if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
                        let frame = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: W, height: H))
                        w.setFrame(NSRect(origin: w.frame.origin, size: frame.size), display: true)
                        w.center()
                        debug("window: \(w.frame) zoomed \(w.isZoomed) content \(w.contentView?.bounds ?? .zero) style \(w.styleMask.rawValue) screen \(w.screen?.frame ?? .zero) occluded \(!w.occlusionState.contains(.visible))")
                    }
                case "import": model.importFiles([URL(fileURLWithPath: a[1])], openFirst: false)
                case "openfirst": if let b = model.items.first { model.open(b) }
                case "opentitle":
                    let prefix = line.dropFirst(10).trimmingCharacters(in: .whitespaces)
                    if let b = model.items.first(where: { $0.title.hasPrefix(prefix) }) { model.open(b) }
                case "goto": model.reader?.restart(at: a.count > 1 ? a[1] : "")
                case "open": if let n = Int(a[1]), n < model.items.count { model.open(model.items[n]) }
                case "library": model.closeReader()
                case "view": model.libraryView = a[1]
                case "next": model.reader?.next()
                case "back": model.reader?.back()
                case "size": if let d = Int(a[1]) { model.reader?.changeSize(d) }
                case "panel": model.reader?.panel = "appearance"
                case "chrome": model.reader?.chrome = true
                case "escape": model.reader?.escape()
                case "theme": model.themeName = a[1]; model.reader?.retint()
                case "pages": model.pagesMode = a[1]; model.reader?.relayout()
                case "note":
                    if let x = Double(a[1]), let y = Double(a[2]) {
                        model.reader?.click(at: CGPoint(x: x, y: y), onRight: a.count > 3 && a[3] == "1", fraction: 0.5)
                    }
                case "sync": await model.syncNow(catalog: true)
                // select X1 Y1 X2 Y2 R: drag in page points; R=1 on the right page
                case "select":
                    let n = line.split(separator: " ").dropFirst().compactMap { Double($0) }
                    if n.count >= 4 { model.reader?.drag(from: CGPoint(x: n[0], y: n[1]), to: CGPoint(x: n[2], y: n[3]), onRight: n.count > 4 && n[4] == 1) }
                case "highlight": model.reader?.saveSelection(color: a.count > 1 ? a[1] : "yellow")
                case "click":
                    let n = line.split(separator: " ").dropFirst().compactMap { Double($0) }
                    if n.count >= 3 { model.reader?.click(at: CGPoint(x: n[0], y: n[1]), onRight: n.count > 3 && n[3] == 1, fraction: n[2]) }
                case "follownote": model.reader?.followNote()
                case "return": model.reader?.returnToPassage()
                case "contents": model.reader?.panel = "contents"; model.reader?.loadContents()
                case "highlights": model.reader?.panel = "highlights"
                case "jumpto": if let r = model.reader, let i = Int(a[1]), let it = r.contents?.first(where: { $0.index == i }) { r.jump(it) }
                case "openhl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { r.open(hs[i]) } }
                case "removehl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { model.removeHighlight(r.record.digest, hs[i].id) } }
                case "recolorhl": if let r = model.reader, let i = Int(a[1]) { let hs = model.highlights(r.record.digest); if i < hs.count { r.recolor(hs[i], a[2]) } }
                case "resolvehl": if let r = model.reader, let id = model.highlightConflicts(r.record).first { model.resolveHighlight(r.record, id: id, keepMine: a.count > 1 && a[1] == "mine") }
                case "choose": if let rec = model.choosing { model.resolve(rec, keepMine: a.count > 1 && a[1] == "mine") }
                case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(a[1]) ?? 1) * 1e9))
                case "snap": snap(to: a[1])
                case "log": log(model, to: a[1])
                case "frame": if let w = mainWindow() { debug("frame: \(w.frame) content \(w.contentView?.bounds ?? .zero) key \(w.isKeyWindow) active \(NSApp.isActive)") }
                case "quit": NSApp.terminate(nil)
                default: break
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    /// The reader window: the largest visible window that can become main.
    @MainActor
    static func mainWindow() -> NSWindow? {
        NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    @MainActor
    static func snap(to path: String) {
        guard let w = mainWindow(), let view = w.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        // A sheet is its own window; save it beside the main capture.
        if let sheet = w.attachedSheet, let sv = sheet.contentView, let srep = sv.bitmapImageRepForCachingDisplay(in: sv.bounds) {
            sv.cacheDisplay(in: sv.bounds, to: srep)
            try? srep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path.replacingOccurrences(of: ".png", with: "-sheet.png")))
        }
    }

    @MainActor
    static func log(_ model: AppModel, to path: String) {
        var o: [String: Any] = ["reader": model.reader != nil, "items": model.items.count, "sync": model.syncStatus]
        if let r = model.reader {
            o["title"] = r.record.title
            o["left"] = r.left?.progress ?? ""
            o["right"] = r.right?.progress ?? ""
            o["percentage"] = r.left?.percentage ?? -1
            o["note"] = r.note?.text ?? ""
            o["unresolved"] = r.unresolved ?? ""
            o["conflicts"] = model.highlightConflicts(r.record)
            o["failure"] = r.failure ?? ""
            o["returnTo"] = r.returnTo ?? ""
            o["contents"] = r.contents?.count ?? -1
            o["cells"] = r.left?.cells.count ?? -1
            if let sel = r.selection { o["selection"] = "\(sel.lo)..<\(sel.hi) right=\(sel.onRight)" }
            o["highlights"] = model.highlights(r.record.digest).map { "\($0.color) \($0.start.split(separator: ":").dropFirst(2).prefix(2).joined(separator: ":"))-\($0.end.split(separator: ":")[3]) \($0.quote.prefix(40))" }
            if let g = r.geometry { o["page"] = "\(Int(g.pageWidth))x\(Int(g.pageHeight))@\(g.scale) twoUp=\(g.twoUp)" }
            if let l = r.left { o["leftHash"] = String(SHA256.hash(data: l.pixels).map { String(format: "%02x", $0) }.joined().prefix(16)); o["leftText"] = String(l.text.prefix(60)) }
        }
        o["saved"] = model.books.map { "\($0.title): \($0.progress ?? "-")" }
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(d); h.write(Data([0x0A])); try? h.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: d + Data([0x0A]))
        }
    }
}

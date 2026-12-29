import AppKit
import SwiftUI

/// Search timing for the verification driver. Inactive unless `SANGUINE_SCRIPT` is set.
/// Times, from the final key event the driver posts:
///   state  — the model holds rows for the final query, or a finished miss;
///   appear — SwiftUI inserted the first row, or the miss line, into the view tree;
///   commit — the next main run loop turn after `appear`, after Core Animation committed that frame.
/// The screen shows a commit at its next refresh, up to one display interval later.
@MainActor
enum SearchProbe {
    static let enabled = ProcessInfo.processInfo.environment["SANGUINE_SCRIPT"] != nil
    static var appeared: [String: CFAbsoluteTime] = [:]
    static var committed: [String: CFAbsoluteTime] = [:]

    static func shown(_ key: String) {
        guard enabled, appeared[key] == nil else { return }
        appeared[key] = CFAbsoluteTimeGetCurrent()
        DispatchQueue.main.async { if committed[key] == nil { committed[key] = CFAbsoluteTimeGetCurrent() } }
    }
}

extension View {
    /// Reports to `SearchProbe` when this view appears or its key becomes non-nil.
    func searchProbe(_ key: String?) -> some View {
        onAppear { if let key { SearchProbe.shown(key) } }
            .onChange(of: key) { _, k in if let k { SearchProbe.shown(k) } }
    }
}

/// Driver commands that type into the focused field with real key events and time the result:
///   trial LABEL MS TEXT                 type TEXT, one key every MS milliseconds, then measure
///   trialedit LABEL MS FIRST N SECOND   type FIRST, press Delete N times, type SECOND, then measure
///   timing PATH                         where trial results go, one JSON line each
@MainActor
enum ScriptTiming {
    static var path = "/tmp/sanguine-timing.jsonl"

    static func handle(_ line: String, model: AppModel) async -> Bool {
        let a = line.split(separator: " ").map(String.init)
        switch a.first {
        case "timing": path = a[1]; return true
        case "trial" where a.count >= 4:
            let text = a[3...].joined(separator: " ")
            await reset(model)
            let t0 = await type(text, ms: Double(a[2]) ?? 80)
            await measure(a[1], text, t0, model)
            return true
        case "trialedit" where a.count >= 6:
            await reset(model)
            let ms = Double(a[2]) ?? 40
            _ = await type(a[3], ms: ms)
            for _ in 0..<(Int(a[4]) ?? 0) { await key("\u{7F}", code: 51); try? await Task.sleep(nanoseconds: UInt64(ms * 1e6)) }
            let t0 = await type(a[5], ms: ms)
            await measure(a[1], a[5], t0, model)
            return true
        default: return false
        }
    }

    /// An empty field and an idle panel before each trial.
    private static func reset(_ model: AppModel) async {
        guard let r = model.reader else { return }
        if !(r.sidebarOn && model.settings.sideTab == "search") { r.setSidebar("search"); try? await Task.sleep(nanoseconds: 400_000_000) }
        r.search.query = ""
        try? await Task.sleep(nanoseconds: 500_000_000)
        SearchProbe.appeared = [:]
        SearchProbe.committed = [:]
    }

    /// Posts one key down and up to the key window. Returns when the down event was posted.
    @discardableResult
    private static func key(_ c: String, code: UInt16) async -> CFAbsoluteTime {
        guard let w = Script.mainWindow() else { return 0 }
        let t = CFAbsoluteTimeGetCurrent()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c,
                                        isARepeat: false, keyCode: code) {
                NSApp.postEvent(e, atStart: false)
            }
        }
        return t
    }

    private static func type(_ text: String, ms: Double) async -> CFAbsoluteTime {
        var last: CFAbsoluteTime = 0
        for (i, ch) in text.enumerated() {
            if i > 0 { try? await Task.sleep(nanoseconds: UInt64(ms * 1e6)) }
            last = await key(String(ch), code: ch == " " ? 49 : 0)
        }
        return last
    }

    private static func measure(_ label: String, _ text: String, _ t0: CFAbsoluteTime, _ model: AppModel) async {
        guard let r = model.reader else { return }
        let q = text.trimmingCharacters(in: .whitespaces)
        var state: Double?
        var rows = 0
        let deadline = t0 + 8
        while CFAbsoluteTimeGetCurrent() < deadline {
            let s = r.search
            if state == nil, s.searched == q, !s.hits.isEmpty || s.state == .done {
                state = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                rows = s.hits.count
            }
            if state != nil, SearchProbe.committed[q] != nil { break }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        let ms = { (t: CFAbsoluteTime?) -> Any in t.map { ($0 - t0) * 1000 } ?? NSNull() }
        let o: [String: Any] = ["label": label, "query": q, "field": r.search.query, "state": state ?? NSNull(), "appear": ms(SearchProbe.appeared[q]),
                                "commit": ms(SearchProbe.committed[q]), "rows": rows, "final": "\(r.search.state) \(r.search.hits.count)"]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(d); h.write(Data([0x0A])); try? h.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: d + Data([0x0A]))
        }
    }
}

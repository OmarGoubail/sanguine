import AppKit
import SwiftUI
import SanguineCore

@main
struct SanguineApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Window("Sanguine", id: "main") {
            RootView()
                .environmentObject(delegate.model)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 1240, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open EPUB…") { delegate.model.chooseFiles() }.keyboardShortcut("o")
            }
            CommandGroup(after: .appSettings) {
                Button("Devices…") { delegate.model.openAccess(.devices) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Agents…") { delegate.model.openAccess(.agents) }
            }
            CommandMenu("Read") {
                Button("Next Page  →") { delegate.model.reader?.next() }
                Button("Previous Page  ←") { delegate.model.reader?.back() }
                Divider()
                Button("Larger Type") { delegate.model.reader?.changeSize(1) }.keyboardShortcut("+")
                Button("Smaller Type") { delegate.model.reader?.changeSize(-1) }.keyboardShortcut("-")
                Button("Search Book") { delegate.model.reader?.setSidebar("search") }.keyboardShortcut("f")
                Divider()
                Button("Library") { delegate.model.closeReader() }.keyboardShortcut("l")
                Button("Sync Now") { Task { await delegate.model.syncNow(catalog: true) } }.keyboardShortcut("r")
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        ZStack(alignment: .bottom) {
            if let a = app.access { AccessView(model: a) { app.access = nil } }
            else if let r = app.reader { ReaderView(model: r) } else { LibraryView() }
            if let t = app.toast {
                Text(t).font(Fonts.ui(13, bold: true)).padding(.horizontal, 16).padding(.vertical, 10)
                    .foregroundStyle(app.palette.paper)
                    .background(app.palette.ink, in: RoundedRectangle(cornerRadius: app.palette.radius))
                    // In a book, above the footer and the Return strip, so it never covers either.
                    .padding(.bottom, app.reader == nil ? 56 : ReaderView.footerHeight + ReaderView.returnHeight + 14)
                    .transition(.opacity)
            }
        }
        .environment(\.palette, app.palette)
        // System controls follow the theme's paper, not the Mac's appearance.
        .preferredColorScheme(app.palette.isDark ? .dark : .light)
        .animation(.easeOut(duration: 0.15), value: app.toast)
        .sheet(item: $app.choosing) { rec in ChooseView(record: rec).environmentObject(app).environment(\.palette, app.palette) }
        .sheet(item: $app.journalSheet) { s in JournalSheetView(sheet: s).environmentObject(app).environment(\.palette, app.palette) }
        .alert(item: $app.notice) { n in Alert(title: Text(n.title), message: Text(n.message)) }
        .navigationTitle(app.reader.map { "\($0.record.title) — Sanguine" } ?? "Sanguine — Library")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model = AppModel()
    private var monitor: Any?
    private var pending: [URL] = []
    private var launched = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // A dead engine must not take the app down with it.
        signal(SIGPIPE, SIG_IGN)
    }

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        _ = model
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return self.handle(e) ? nil : e
        }
        if !pending.isEmpty { model.importFiles(pending, openFirst: true); pending = [] }
        if let script = ProcessInfo.processInfo.environment["SANGUINE_SCRIPT"] { Script.run(path: script, model: model) }
    }

    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        let epubs = urls.filter { $0.isFileURL }
        if launched { model.importFiles(epubs, openFirst: true) } else { pending += epubs }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) { model.closeReader() }

    /// Ink's desktop keys: ← → Space PageUp PageDown Esc ⌫ + − T M C H S Q F / 1 2 0.
    @MainActor
    private func handle(_ e: NSEvent) -> Bool {
        if e.modifierFlags.intersection([.command, .control, .option]).isEmpty == false { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        // A journal sheet over the reader keeps its keys; no page turns behind it.
        if model.journalSheet != nil { return false }
        guard model.access == nil, let r = model.reader else { return false }
        switch e.keyCode {
        case 124, 121, 49: r.next(); return true      // → PageDown Space
        case 123, 116: r.back(); return true          // ← PageUp
        case 53: r.escape(); return true              // Esc
        case 51: r.returnToPassage(); return true     // ⌫ Back to the last jump
        default: break
        }
        switch e.charactersIgnoringModifiers {
        case "+", "=": r.changeSize(1); return true
        case "-": r.changeSize(-1); return true
        case "t": r.openAa(); return true
        case "m": r.chrome.toggle(); return true
        case "c": r.setSidebar("contents"); return true
        case "h": r.setSidebar("highlights"); return true
        case "s": r.setSidebar(); return true
        case "q": r.toggleQuiet(); return true
        case "1": r.setColumns("One"); return true
        case "2": r.setColumns("Two"); return true
        case "0": r.setColumns("Auto"); return true
        case "f": r.toggleFlow(); return true
        case "/": r.setSidebar("search"); return true
        case "j": r.composeThought(); return true
        default: return false
        }
    }
}

import AppKit
import Combine
import SanguineCore

/// Counts estimated reading time for the open book into `stats.json`. Private to this Mac; nothing is sent.
///
/// The clock runs only while a page of text is on screen in the focused, visible window of the active app, with no
/// note, Appearance, covering sidebar, sheet, or Devices and Agents over it, and the Mac awake and unlocked. The reader's own turns,
/// scrolls, clicks and selections renew it. A jump restarts it. Progress is never read or written here.
@MainActor
final class ReadingMeter {
    let store: StatsStore
    private unowned let app: AppModel
    private var clock: ReadingClock
    private weak var reader: ReaderModel?
    private var digest: String?
    /// Why the Mac is away: sleep, screens off, locked, or another user's session.
    private var away: Set<String> = []
    private var readerChanges: AnyCancellable?
    private var appChanges: AnyCancellable?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var scheduled = false

    init(store: StatsStore, app: AppModel) {
        self.store = store
        self.app = app
        // Tests may shorten the idle limit to check it in real time.
        let idle = ProcessInfo.processInfo.environment["SANGUINE_STATS_IDLE"].flatMap(Double.init) ?? ReadingClock.defaultIdleLimit
        clock = ReadingClock(idleLimit: idle)
        appChanges = app.objectWillChange.sink { [weak self] _ in self?.schedule() }
        let nc = NotificationCenter.default
        for n in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                  NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                  NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didMiniaturizeNotification,
                  NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification] {
            observe(nc, n) { $0.evaluate() }
        }
        let ws = NSWorkspace.shared.notificationCenter
        let dc = DistributedNotificationCenter.default()
        for (center, on, off, reason) in [
            (ws, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "sleep"),
            (ws, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, "screens"),
            (ws, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, "session"),
            (dc, Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"), "lock"),
        ] as [(NotificationCenter, Notification.Name, Notification.Name, String)] {
            observe(center, on) { $0.away.insert(reason); $0.evaluate() }
            observe(center, off) { $0.away.remove(reason); $0.evaluate() }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ f: @escaping @MainActor (ReadingMeter) -> Void) {
        let t = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
        tokens.append((center, t))
    }

    func attach(_ r: ReaderModel) {
        detach()
        reader = r
        digest = r.record.digest
        readerChanges = r.objectWillChange.sink { [weak self] _ in self?.schedule() }
        evaluate()
    }

    /// The book closed or the app quits: counts the last interval and writes the file.
    func detach() {
        stop()
        readerChanges = nil
        reader = nil
        digest = nil
        store.flush()
    }

    /// Real input on the page. Called by the reader, never by layout, redraw or autosave.
    func input() {
        evaluate()
        if !clock.isRunning { debug("stats: input ignored: \(blocked ?? "?")") }
        add(clock.input(.now()))
    }

    /// The Scroll column moved. Counts only a wheel or trackpad scroll or a scroller drag that is happening now,
    /// never reflow or resizing. `currentEvent` keeps the last event long after it ends, hence the age check.
    func scrolled() {
        guard NSApp.keyWindow?.inLiveResize != true, let e = NSApp.currentEvent,
              ProcessInfo.processInfo.systemUptime - e.timestamp < 0.5 else { return }
        switch e.type {
        case .scrollWheel, .leftMouseDragged, .leftMouseDown: input()
        default: break
        }
    }

    /// A jump or return landed on other text. Browsing before it is not reading.
    func restart() { clock.restart(.now()) }

    var counting: Bool { store.stats.counting }

    func setCounting(_ on: Bool) {
        if !on { stop() }
        store.setCounting(on)
        evaluate()
    }

    func clear() { store.clear() }

    /// Simulated system events for the verification driver: sleep, wake, lock, unlock.
    func simulate(_ event: String) {
        switch event {
        case "sleep": away.insert("sleep")
        case "wake": away.remove("sleep")
        case "lock": away.insert("lock")
        case "unlock": away.remove("lock")
        default: return
        }
        evaluate()
    }

    /// Ends the interval and writes at once, so sleep, lock or quitting from the background loses nothing counted.
    private func stop() {
        add(clock.stop(.now()))
        store.flush()
    }

    private func add(_ credits: [ReadingCredit]) {
        guard let digest, !credits.isEmpty else { return }
        store.add(digest, credits)
        debug("stats: +\(credits.map { "\($0.day) \(String(format: "%.1f", $0.seconds))s" }.joined(separator: ", "))")
    }

    /// Published values change before they are set, so the check runs once on the next turn of the main loop.
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.evaluate()
        }
    }

    private func evaluate() {
        if textVisible {
            if !clock.isRunning { clock.start(.now()); debug("stats: start") }
        } else if clock.isRunning {
            stop()
            debug("stats: stop")
        }
    }

    private var textVisible: Bool { blocked == nil }

    /// Why no text counts now, or nil when it does.
    private var blocked: String? {
        guard let r = reader, digest != nil else { return "no book" }
        if store.readOnly { return "read-only" }
        if !store.stats.counting { return "paused" }
        if !away.isEmpty { return "away: \(away.sorted().joined(separator: ","))" }
        if !NSApp.isActive || NSApp.isHidden { return "app inactive" }
        guard let w = NSApp.keyWindow else { return "no key window" }
        if !w.isVisible || w.isMiniaturized || !w.occlusionState.contains(.visible) { return "window hidden" }
        if w.attachedSheet != nil || app.journalSheet != nil || app.choosing != nil || app.notice != nil { return "sheet" }
        // Devices and Agents replace the page while the book stays open underneath.
        if app.access != nil { return "devices" }
        return r.textOnScreen ? nil : "covered"
    }
}

extension ReaderModel {
    /// A page of text the reader can read: loaded, and not covered by a note, Appearance or a sidebar over the page.
    var textOnScreen: Bool {
        !loading && failure == nil && left != nil && note == nil && panel == nil && !(narrow && sideOverlay) && !app.previewing
    }
}

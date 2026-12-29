import CoreGraphics
import Foundation
import Observation

/// One reading session. The engine draws every page; this model decides what is saved.
///
/// Position rules (docs/reading-position.md, desktop/README.md):
/// - A turn that moves saves the new page's progress string.
/// - Opening, resizing and starting over save nothing.
/// - A saved place the engine refuses stays saved. The reader chooses to start over; the app never guesses.
@Observable @MainActor
final class ReaderModel {
    enum Problem: Equatable {
        /// The saved place is not in this copy. The saved string is unchanged.
        case savedPlaceRefused(String)
        /// The engine or the copy failed. Reopening uses the last saved place.
        case failed(String)
    }

    let digest: String
    let title: String
    private let session: EngineSession
    private let save: (String, Double) -> Void

    private(set) var page: EnginePage?
    private(set) var problem: Problem?
    /// The nearest contents heading at or before the page, with its part when the contents are nested,
    /// as in "Book One: 1805 · Chapter I". Empty before the first heading and while a heading is being located.
    private(set) var chapter = ""
    /// Pages after this one in the chapter, from the engine's count for the current layout.
    /// Nil when there is no verified count, for example after resuming in the middle of a page.
    private(set) var pagesLeft: Int?
    /// The last turn reached the start or end of the book and the page did not move.
    private(set) var atEdge: Edge?
    enum Edge { case start, end }
    /// The contents, in book order. Empty until the engine sends them, and for a book without contents.
    private(set) var contents: [ContentsItem] = []
    /// The contents entry the chapter label names, or nil when the label is empty.
    private(set) var chapterIndex: Int?
    /// The passage before the latest deliberate jump. Turns and reflows keep it; Return and the next jump replace it.
    private(set) var returnPassage: ReturnPassage?
    /// The search match the reader picked, marked wherever its bytes are on the page.
    private(set) var mark: MarkRange?
    /// Why the latest jump did not move. The page, the saved place and the way back are unchanged.
    private(set) var jumpRefused: String?
    /// True while the highlight layer holds a selection. Turns wait until it ends.
    var selecting = false

    private var saved: String
    /// The place the latest open asked for, until its reply arrives. A layout change before then reopens this place,
    /// not the saved one: after Start over, the saved place may be one the engine refused.
    private var opening: String?
    private var openSeq = 0
    private var settings: PageSettings?
    /// The layout of the last open or resize sent, and the layout of the page on screen.
    private var sentLayout: PageSettings?
    private var pageLayout: PageSettings?
    /// Located contents headings by index: spine, offset and chapter fingerprint. Nil inside means locate refused.
    private var located: [Int: Located?] = [:]
    private struct Located { let spine: Int; let offset: Int; let hash: String }
    /// Page starts per chapter and layout, from `paginate`. Nil inside means the count was refused.
    private var counts: [CountKey: [Int]?] = [:]
    private struct CountKey: Hashable { let spine: Int; let layout: [String] }

    init(digest: String, title: String, saved: String?, session: EngineSession, save: @escaping (String, Double) -> Void) {
        self.digest = digest
        self.title = title
        self.saved = saved ?? ""
        self.session = session
        self.save = save
    }

    /// Called whenever the page area changes size. Opens on first layout, then reflows without saving.
    func layout(_ s: PageSettings) {
        guard s != settings else { return }
        settings = s
        if page == nil {
            if let target = opening { open(target) } else if problem == nil { open(saved) }
        } else {
            run(EngineSession.resizeRequest(s), save: false)
        }
    }

    func turn(forward: Bool) {
        guard page != nil, problem == nil, !selecting else { return }
        jumpRefused = nil
        run(["op": forward ? "next" : "back"], save: true)
    }

    /// The exact normalized chapter text `start..<end` of the chapter in view, at most 4096 bytes.
    func quote(start: Int, end: Int) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            session.send(["op": "quote", "start": start, "end": end], { r -> String in
                guard let q = r["quote"] as? String else { throw EngineError.malformed("quote reply without quote") }
                return q
            }, closed: { c.resume(throwing: CancellationError()) }) { c.resume(with: $0) }
        }
    }

    /// Opens the first page after a refused saved place. Saves nothing until the reader turns a page.
    func startOver() { open("") }

    /// Reopens after an engine failure at the last page the engine confirmed, or the saved place before any page.
    /// Turns that never got a reply are not repeated.
    func retry() { open(page?.progress ?? saved) }

    /// Stops callbacks before the engine is released.
    func close() { session.close() }

    private func open(_ progress: String) {
        guard let s = settings else { return }
        problem = nil
        if !progress.isEmpty && !Position.isSanguine(progress) {
            problem = .savedPlaceRefused(progress)
            return
        }
        openSeq += 1
        opening = progress
        run(EngineSession.openRequest(s, progress: progress), save: false, opening: progress)
    }

    /// The contents, for the chapter label. A book without contents shows none.
    private func loadContents() {
        session.send(["op": "contents"], DeskReply.contents) { [weak self] result in
            guard let self, case .success(let items) = result else { return }
            contents = items
            refreshPlace()
        }
    }

    /// Queues the request immediately, so pages arrive in the order the reader asked for them.
    private func run(_ body: [String: Any], save shouldSave: Bool, opening: String? = nil) {
        if body["op"] as? String == "open" || body["op"] as? String == "resize" { sentLayout = settings }
        let layout = sentLayout
        let seq = openSeq
        session.send(body, DeskReply.page) { [weak self] result in
            guard let self else { return }
            if opening != nil {
                // A newer open replaced this one: its page or refusal no longer describes the session.
                guard seq == openSeq else { return }
                self.opening = nil
            }
            switch result {
            case .success(let next):
                let before = page?.progress
                show(next, layout: layout)
                if opening != nil && contents.isEmpty { loadContents() }
                guard shouldSave else { return }
                if next.progress == before {
                    atEdge = next.percentage >= 0.5 ? .end : .start
                } else {
                    atEdge = nil
                    saved = next.progress
                    save(next.progress, next.percentage)
                }
            case .failure(let error as EngineError) where error.isRefusal && opening?.isEmpty == false:
                problem = .savedPlaceRefused(opening!)
            case .failure(let error):
                problem = .failed(String(describing: error))
            }
        }
    }

    private func show(_ next: EnginePage, layout: PageSettings?) {
        page = next
        pageLayout = layout
        refreshPlace()
    }

    // MARK: Jumps and Return

    /// Moves to `target` and saves the new page. The page left becomes the one way back.
    /// A refused jump keeps the page, the saved place and the earlier way back.
    func jump(_ target: JumpTarget) {
        guard let s = settings else { return }
        switch target {
        case .contents(let item):
            guard item.enabled else { return }
            navigate(["op": "jump", "spine": item.spine, "fragment": item.fragment], mark: nil, returning: false)
        case .match(let hit):
            navigate(EngineSession.openRequest(s, progress: hit.target), mark: hit.range, returning: false)
        case .progress(let p):
            guard Position.isSanguine(p) else { jumpRefused = "This place is not in this copy."; return }
            navigate(EngineSession.openRequest(s, progress: p), mark: nil, returning: false)
        }
    }

    /// Reopens the passage before the latest jump with the current settings, saves it and clears the way back.
    func returnToPassage() {
        guard let back = returnPassage, let s = settings else { return }
        navigate(EngineSession.openRequest(s, progress: back.progress), mark: nil, returning: true)
    }

    /// Forgets the way back. Nothing moves.
    func dropReturn() { returnPassage = nil }

    /// A deliberate move to an exact place, as from a highlight or another device's offer.
    func go(to progress: String) { jump(.progress(progress)) }

    /// Queues a jump in order with turns. Only a reply for the current open applies, and only a move saves.
    private func navigate(_ body: [String: Any], mark: MarkRange?, returning: Bool) {
        guard page != nil, problem == nil, opening == nil else { return }
        jumpRefused = nil
        if body["op"] as? String == "open" { sentLayout = settings }
        let layout = sentLayout
        let seq = openSeq
        session.send(body, DeskReply.page) { [weak self] result in
            guard let self, seq == openSeq, let left = page else { return }
            switch result {
            case .success(let next):
                let label = chapter.isEmpty ? "\(Int((left.percentage * 100).rounded(.down)))% read" : chapter
                let back = ReturnPassage(progress: left.progress, label: label, pageText: left.text)
                show(next, layout: layout)
                atEdge = nil
                self.mark = mark
                returnPassage = returning ? nil : back
                saved = next.progress
                save(next.progress, next.percentage)
            case .failure(let error as EngineError) where error.isRefusal:
                jumpRefused = returning ? "The passage could not be reopened." : "That place could not be shown."
            case .failure(let error):
                problem = .failed(String(describing: error))
            }
        }
    }

    // MARK: Chapter and pages left

    /// Recomputes the chapter label and pages left for the page on screen. Asks the engine only for what is missing:
    /// `locate` for headings in the current chapter, and one `paginate` per chapter and layout. Never the whole book.
    private func refreshPlace() {
        guard let page, let here = Position.parse(page.progress) else {
            chapter = ""
            chapterIndex = nil
            pagesLeft = nil
            return
        }
        let place = headings(at: here)
        chapter = place?.label ?? ""
        chapterIndex = chapter.isEmpty ? nil : place?.index
        // Front matter has no chapter, so a count there would read as the end of the book.
        // A count needs every heading in this entry placed, because the chapter can end inside the entry.
        pagesLeft = chapter.isEmpty ? nil : place.flatMap { remaining(at: here, before: $0.next) }
    }

    /// The nearest heading at or before `here`, and where the next heading in this entry starts.
    /// Headings in earlier entries are before it by spine order. Headings in this entry count only once `locate`
    /// confirms their offset in the same chapter text. Nil while any heading of this entry is still being located,
    /// or when one could not be placed, so neither the label nor the count can be wrong.
    private func headings(at here: Position.Point) -> (label: String, next: Int?, index: Int?)? {
        var best: (index: Int, spine: Int, offset: Int)?
        var next: Int?
        var pending = false
        for (i, item) in contents.enumerated() where item.enabled && item.spine <= here.spine {
            var point = (spine: item.spine, offset: 0)
            if item.spine == here.spine {
                guard let entry = located[i] else {
                    locate(i, item)
                    pending = true
                    continue
                }
                guard let at = entry else {
                    pending = true
                    continue
                }
                guard at.spine < here.spine || (at.spine == here.spine && at.hash == here.hash) else { continue }
                point = (at.spine, at.offset)
            }
            if (point.spine, point.offset) > (here.spine, here.offset) {
                if point.spine == here.spine { next = min(next ?? .max, point.offset) }
                continue
            }
            if let b = best, (b.spine, b.offset) > (point.spine, point.offset) { continue }
            best = (i, point.spine, point.offset)
        }
        guard !pending else { return nil }
        guard let best else { return ("", next, nil) }
        let item = contents[best.index]
        guard item.depth > 0, let part = contents[..<best.index].last(where: { $0.depth == item.depth - 1 }) else {
            return (item.label, next, best.index)
        }
        return ("\(part.label) · \(item.label)", next, best.index)
    }

    private func locate(_ index: Int, _ item: ContentsItem) {
        guard !locating.contains(index) else { return }
        locating.insert(index)
        session.send(["op": "locate", "spine": item.spine, "fragment": item.fragment], { $0 }) { [weak self] result in
            guard let self else { return }
            locating.remove(index)
            if case .success(let r) = result, let spine = r["spine"] as? Int, let offset = r["offset"] as? Int,
               let progress = r["progress"] as? String, let p = Position.parse(progress) {
                located[index] = Located(spine: spine, offset: offset, hash: p.hash)
            } else {
                located[index] = .some(nil)
            }
            refreshPlace()
        }
    }

    private var locating: Set<Int> = []

    /// Pages left from the engine's canonical page starts for this entry and layout. Shown only when the page
    /// begins exactly at one of those starts; after a mid-page resume or a reflow, the count would be a guess.
    /// `before` is the next heading's offset in this entry; pages that start there or later belong to the next chapter.
    private func remaining(at here: Position.Point, before next: Int?) -> Int? {
        guard let layout = pageLayout else { return nil }
        let key = CountKey(spine: here.spine, layout: layout.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
        guard let entry = counts[key] else {
            count(key, layout: layout)
            return nil
        }
        guard let starts = entry, let i = starts.firstIndex(of: here.offset) else { return nil }
        return starts[(i + 1)...].prefix { $0 < (next ?? .max) }.count
    }

    private func count(_ key: CountKey, layout: PageSettings) {
        counts[key] = .some(nil)
        let body = layout.fields.merging(["op": "paginate", "spine": key.spine]) { a, _ in a }
        session.send(body, { r -> [Int] in
            guard r["spine"] as? Int == key.spine, let starts = r["starts"] as? [Int] else {
                throw EngineError.malformed("paginate reply without starts")
            }
            return starts
        }) { [weak self] result in
            guard let self else { return }
            if case .success(let starts) = result { counts[key] = starts }
            refreshPlace()
        }
    }
}

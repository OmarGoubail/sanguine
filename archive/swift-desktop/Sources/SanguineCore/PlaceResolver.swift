import Foundation

/// Checks path places against the owner's own copy with a private `desk` process per edition. The reader's engine
/// and saved positions are never touched: `locate` and `search` move nothing, and nothing here writes progress.
/// Not thread-safe; run one resolver on one background queue.
public final class PlaceResolver {
    let desk: URL
    let fontPrefix: String
    /// The verified EPUB copy for an edition, or nil when the library does not hold it.
    let file: (String) -> URL?

    public init(desk: URL, fontPrefix: String, file: @escaping (String) -> URL?) {
        self.desk = desk; self.fontPrefix = fontPrefix; self.file = file
    }

    /// One check per draft step that names a place or a candidate.
    public func check(_ steps: [PathDraftStep]) -> [String: PlaceCheck] {
        var out: [String: PlaceCheck] = [:]
        for s in steps where s.kind == "reading" && s.candidate != nil {
            out[s.id] = PlaceCheck(.notInLibrary, "AI names a book. Sanguine cannot check it until the book is in your library.")
        }
        let reading = steps.filter(\.needsCheck)
        for (edition, group) in Dictionary(grouping: reading, by: { $0.edition! }) {
            out.merge(withEngine(edition, ids: group.map(\.id)) { e, contents in
                Dictionary(uniqueKeysWithValues: group.map { ($0.id, resolve($0, e, contents)) })
            }) { $1 }
        }
        return out
    }

    /// Checks accepted reading nodes again: the edition is still here and each range's chapters still have the
    /// same fingerprints. A different fingerprint is "changed"; the range is never moved.
    public func recheck(_ nodes: [PathNode]) -> [String: PlaceCheck] {
        var out: [String: PlaceCheck] = [:]
        for n in nodes where n.kind == "reading" && n.candidate != nil {
            out[n.id] = PlaceCheck(.notInLibrary, "Not in your library")
        }
        let reading = nodes.filter { $0.kind == "reading" && $0.edition != nil && $0.range != nil }
        for (edition, group) in Dictionary(grouping: reading, by: { $0.edition! }) {
            out.merge(withEngine(edition, ids: group.map(\.id)) { e, _ in
                var found: [String: PlaceCheck] = [:]
                for n in group {
                    guard let r = n.range, let a = Position.parse(r.start), let b = Position.parse(r.end) else {
                        found[n.id] = PlaceCheck(.unresolved, "The stored range is not readable."); continue
                    }
                    let same = [a, b].allSatisfy { p in (try? e.locate(spine: p.spine, fragment: ""))?.hash == p.hash }
                    found[n.id] = same ? PlaceCheck(.verified, "Checked on this Mac", contents: n.contents ?? [], range: r)
                                     : PlaceCheck(.changed, "The chapter text differs from the stored range. Resolve it again from the contents.",
                                                  contents: n.contents ?? [], range: r)
                }
                return found
            }) { $1 }
        }
        return out
    }

    private func withEngine(_ edition: String, ids: [String],
                            _ body: (DeskEngine, [ContentsItem]) -> [String: PlaceCheck]) -> [String: PlaceCheck] {
        guard let url = file(edition) else {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, PlaceCheck(.notInLibrary, "This edition is not in your library.")) })
        }
        do {
            let e = try DeskEngine(executable: desk, epub: url, fontPrefix: fontPrefix)
            defer { e.close() }
            _ = try e.open(PageSettings(width: 400, height: 600, size: 24, margin: 32), progress: "")
            return body(e, try e.contents())
        } catch {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, PlaceCheck(.unresolved, "This copy could not be checked: \(error)")) })
        }
    }

    typealias Point = (spine: Int, offset: Int)
    static func before(_ a: Point, _ b: Point) -> Bool { a.spine < b.spine || (a.spine == b.spine && a.offset < b.offset) }

    /// verified only when the entry exists with the same label, its start and end locate exactly, and an optional
    /// quote matches exactly once inside the range.
    func resolve(_ s: PathDraftStep, _ e: DeskEngine, _ toc: [ContentsItem]) -> PlaceCheck {
        guard let place = s.place else { return PlaceCheck(.unresolved, "No place") }
        /// The entry's index, or the check that refuses it.
        func entry(_ p: PathPlace) -> (Int?, PlaceCheck?) {
            guard let i = toc.firstIndex(where: { $0.spine == p.spine && $0.fragment == p.fragment }) else {
                return (nil, PlaceCheck(.unresolved, "AI says “\(p.label)”. This copy has no contents entry at that place."))
            }
            guard toc[i].label == p.label else {
                return (nil, PlaceCheck(.unresolved, "AI says “\(p.label)”. This copy calls that entry “\(toc[i].label)”."))
            }
            return (i, nil)
        }
        let ei: Int
        let (found, refused) = entry(place)
        guard let si = found else { return refused! }
        if let end = s.end {
            let (j, bad) = entry(end)
            guard let j else { return bad! }
            ei = j
            guard ei >= si else { return PlaceCheck(.unresolved, "The end entry comes before the start.") }
        } else {
            ei = si
        }
        guard let start = try? e.locate(spine: place.spine, fragment: place.fragment) else {
            return PlaceCheck(.unresolved, "The chapter start for “\(place.label)” cannot be found in this copy.")
        }
        guard let endPoint = rangeEnd(after: ei, toc, e) else {
            return PlaceCheck(.unresolved, "The end of “\(toc[ei].label)” cannot be found in this copy.")
        }
        let a: Point = (start.spine, start.offset)
        guard let b = Position.parse(endPoint), Self.before(a, (b.spine, b.offset)) else {
            return PlaceCheck(.unresolved, "The range is empty in this copy.")
        }
        let contents = [place] + (s.end.map { [$0] } ?? [])
        let range = PathRange(start: Position.make(spine: start.spine, offset: start.offset, hash: start.hash), end: endPoint)
        if let q = s.quote {
            var hits = 0
            for spine in a.spine...b.spine {
                // The reader's search. Skipped entries or a stopped search cannot prove the quote is unique.
                guard let found = try? BookSearch.collect({ cursor, n in try e.search(q, limit: n, spine: spine, exact: true, cursor: cursor) }),
                      found.complete else {
                    return PlaceCheck(.unresolved, "The quote could not be checked in this copy.")
                }
                let inside = found.hits.filter { !Self.before(($0.spine, $0.start), a) && Self.before(($0.spine, $0.start), (b.spine, b.offset)) }.count
                // More matches than one search returns: an unseen one could fall inside the range.
                if found.more && hits + inside < 2 {
                    return PlaceCheck(.unresolved, "The quote is too common in this copy to check. Pick the place yourself.", contents: contents)
                }
                hits += inside
            }
            if hits == 0 { return PlaceCheck(.unresolved, "The quote is not in this range of your copy.", contents: contents) }
            if hits > 1 { return PlaceCheck(.unresolved, "The quote appears \(hits) times in this range. Pick the place yourself.", contents: contents) }
        }
        return PlaceCheck(.verified, "Checked on this Mac", contents: contents, range: range)
    }

    /// The exclusive end of the entry at `i`: the next entry at the same or a lower depth, or the end of the last
    /// spine entry the chapter covers.
    func rangeEnd(after i: Int, _ toc: [ContentsItem], _ e: DeskEngine) -> String? {
        let depth = toc[i].depth
        guard let next = toc[(i + 1)...].first(where: { $0.depth <= depth && $0.enabled }) else {
            return Self.entryEnd(toc[i].spine, e)
        }
        guard let b = try? e.locate(spine: next.spine, fragment: next.fragment) else { return nil }
        if b.offset > 0 { return Position.make(spine: b.spine, offset: b.offset, hash: b.hash) }
        // The next entry starts a spine entry: this one ends where the previous spine entry with text ends.
        var spine = b.spine - 1
        while spine >= toc[i].spine {
            if let end = Self.entryEnd(spine, e) { return end }
            spine -= 1
        }
        return nil
    }

    /// Where a spine entry's text ends, from the reader's `locateRange`: `sanguine:1:SPINE:BYTES:HASH`.
    static func entryEnd(_ spine: Int, _ e: DeskEngine) -> String? {
        guard let end = (try? e.locateRange(spine: spine, fragment: ""))?.end, end.spine == spine else { return nil }
        return Position.make(spine: end.spine, offset: end.offset, hash: end.hash)
    }
}

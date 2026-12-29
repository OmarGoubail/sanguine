import Foundation

/// The reader footer's words and numbers for one spread, as the footer shows and speaks them.
///
/// `heading` is the one decision about which chapter the left page is in: `Headings.index` for the left page's
/// first byte, or nil when no heading is certain, such as above a section's first heading or beside a heading
/// with no known place. The page count never names a chapter. It adds page numbers, and pages left only for a
/// chapter that `heading` named, so counting on or off shows the same name.
public struct FooterState: Equatable, Sendable {
    public var chapterText = ""
    public var chapterSpoken = ""
    /// True when `chapterText` is a chapter name rather than a section number.
    public var named = false
    public var leftText: String?
    public var pageText = ""
    public var pageSpoken = ""
    public var fraction = 0.0
    public var ticks: [Double] = []

    public init(left: EnginePage?, right: EnginePage?, pages: PageMap?, heading: String?) {
        guard let left else { return }
        let percent = "\(Int((left.percentage * 100).rounded()))%"
        fraction = left.percentage
        pageText = percent
        pageSpoken = "\(percent) through the book"
        chapterText = "Section \(left.spine + 1)"
        chapterSpoken = chapterText
        let spoken = heading.map { "Chapter: " + ($0.last.map { ".!?".contains($0) } == true ? $0 : $0 + ".") }
        if let heading, let spoken {
            named = true
            chapterText = heading
            chapterSpoken = spoken
        }

        guard let pages, pages.total > 0, let l = pages.page(progress: left.progress) else { return }
        let r = right.flatMap { pages.page(progress: $0.progress) }.flatMap { $0 > l ? $0 : nil }
        let last = r ?? l
        fraction = Double(last + 1) / Double(pages.total)
        if let r {
            pageText = "Pages \(l + 1)–\(r + 1) of \(pages.total)"
            pageSpoken = "Pages \(l + 1) to \(r + 1) of \(pages.total)"
        } else {
            pageText = "Page \(l + 1) of \(pages.total)"
            pageSpoken = "Page \(l + 1) of \(pages.total)"
        }
        var seen = Set<Int>()
        ticks = pages.headings.compactMap { h in
            guard let o = h.offset, let p = pages.page(spine: h.spine, offset: o), p > 0, seen.insert(p).inserted else { return nil }
            return Double(p) / Double(pages.total)
        }

        guard let spoken, let at = Position.parse(left.progress),
              let n = pages.pagesLeft(spine: at.spine, offset: at.offset, lastVisible: last) else { return }
        leftText = n == 0 ? "last page" : "\(n) page\(n == 1 ? "" : "s") left"
        chapterSpoken = n == 0 ? "\(spoken) Last page of this chapter." : "\(spoken) \(n) page\(n == 1 ? "" : "s") left in this chapter."
    }
}

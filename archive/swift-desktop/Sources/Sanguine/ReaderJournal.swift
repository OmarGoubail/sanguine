import SanguineCore

/// The reader's link to the private journal. Nothing here moves a page or saves a position.
extension ReaderModel {
    /// Opens the thought sheet for the left page. The chapter is a verified heading at the page's exact place,
    /// else the neutral "Section N".
    func composeThought() {
        loadContents()
        guard let l = left else { return }
        let point = Position.parse(l.progress)
        app.composeThought(record.digest, chapter: app.location(app.journal(record.digest), spine: l.spine, offset: point?.offset),
                           spine: l.spine, position: l.progress)
    }

    /// Gives the journal the reader's contents and their located places, once each is known.
    func shareHeadings() {
        guard let items = contents else { return }
        app.rememberChapters(record.digest, items)
        if !contentsAt.isEmpty { app.rememberHeadings(record.digest, items, located: contentsAt) }
    }
}

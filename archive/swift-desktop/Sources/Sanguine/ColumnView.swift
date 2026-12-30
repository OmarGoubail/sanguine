import AppKit
import SwiftUI
import SanguineCore

/// Scroll flow: the column's pages, one under the other, in a native scroll view. When pages are added or
/// dropped at either end, the line at the top of the view stays where it is.
struct ColumnView: NSViewRepresentable {
    @ObservedObject var model: ReaderModel
    let palette: Palette

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        sv.borderType = .noBorder
        let doc = ColumnDocument()
        doc.onClick = { [weak coordinator = context.coordinator] id, p in coordinator?.model.columnClick(page: id, at: p) }
        sv.documentView = doc
        sv.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: sv.contentView)
        context.coordinator.scroll = sv
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        let _ = model.app.highlightsVersion
        let _ = model.hit
        context.coordinator.model = model
        context.coordinator.update(items: model.column, pageWidth: model.geometry?.pageWidth ?? 600,
                                   marks: model.column.map { model.marks($0.page) }, request: model.scrollRequest,
                                   step: CGFloat(model.type.size) * 3, dark: palette.isDark, accent: NSColor(palette.accent),
                                   covered: model.returnPoint != nil && model.note == nil ? ReaderView.returnHeight : 0)
    }

    static func dismantleNSView(_ sv: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    @MainActor
    final class Coordinator: NSObject {
        var model: ReaderModel
        weak var scroll: NSScrollView?
        private var token = -1
        private var programmatic = false
        private var ids: [String] = []
        private var tops: [CGFloat] = []
        /// Points at the bottom of the view under the Return strip. Prose there counts as not shown, so screens,
        /// the end of the book and the last line all stop above it. The top line, the anchor, never moves for it.
        private var covered: CGFloat = 0

        init(model: ReaderModel) { self.model = model }

        func update(items: [ColumnItem], pageWidth: CGFloat, marks: [[(CGRect, String)]], request: ReaderModel.ScrollRequest?, step: CGFloat, dark: Bool, accent: NSColor, covered: CGFloat) {
            guard let sv = scroll, let doc = sv.documentView as? ColumnDocument else { return }
            self.covered = covered
            let clip = sv.contentView
            // Where the top line is now, so it can stay there after the pages change.
            let before = anchor()
            var y: CGFloat = 0
            var newTops: [CGFloat] = []
            for it in items { newTops.append(y); y += it.height }
            let viewport = clip.bounds.height
            doc.frame = NSRect(x: 0, y: 0, width: clip.bounds.width, height: max(y + viewport * 0.4, viewport + 1))
            doc.pageWidth = pageWidth
            doc.items = zip(zip(items, newTops), marks).map { ($0.0.0, $0.0.1, $0.1) }
            doc.dark = dark
            doc.accent = accent
            doc.needsDisplay = true
            doc.setAccessibilityValue(items.map(\.page.text).joined(separator: "\n"))
            ids = items.map(\.id)
            tops = newTops
            var target: CGFloat?
            var user = false
            if let r = request, r.token != token {
                token = r.token
                switch r.kind {
                case .anchor(let id, let off): if let i = ids.firstIndex(of: id) { target = tops[i] + off }
                case .screens(let n):
                    target = clip.bounds.origin.y + CGFloat(n) * max(80, viewport - covered - step)
                    user = true
                }
            } else if let (id, off) = before, let i = ids.firstIndex(of: id) {
                target = tops[i] + off
            }
            if let t = target {
                let maxY = max(0, doc.frame.height - viewport)
                let clamped = min(max(0, t), maxY)
                if abs(clamped - clip.bounds.origin.y) > 0.5 {
                    programmatic = !user
                    clip.scroll(to: NSPoint(x: 0, y: clamped))
                    sv.reflectScrolledClipView(clip)
                    programmatic = false
                }
            }
            DispatchQueue.main.async { [weak self] in self?.report(user: user) }
        }

        /// The page at the top of the view and how far past its top the view is.
        private func anchor() -> (String, CGFloat)? {
            guard let sv = scroll, !ids.isEmpty else { return nil }
            let y = sv.contentView.bounds.origin.y
            let i = max(0, (tops.lastIndex { $0 <= y + 0.5 }) ?? 0)
            return (ids[i], y - tops[i])
        }

        @objc func scrolled() {
            if programmatic { return }
            report(user: true)
        }

        private func report(user: Bool) {
            guard let sv = scroll, let doc = sv.documentView, let (id, off) = anchor() else { return }
            let y = sv.contentView.bounds.origin.y, full = sv.contentView.bounds.height
            let content = tops.last.map { last in last + (doc.frame.height - full * 0.4 - last) } ?? 0
            let viewport = full - covered
            model.columnScrolled(top: id, offset: off, toTop: y, toBottom: content - (y + viewport), viewport: viewport, user: user)
        }
    }
}

/// Draws the column's pages, cut to their ink, centred, with their highlights.
final class ColumnDocument: NSView {
    var items: [(ColumnItem, CGFloat, [(CGRect, String)])] = []
    var pageWidth: CGFloat = 600
    var dark = false
    var accent = NSColor.systemRed
    var onClick: ((String, CGPoint) -> Void)?
    private var downAt: NSPoint?

    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let x = ((bounds.width - pageWidth) / 2).rounded()
        for (it, top, marks) in items {
            let frame = CGRect(x: x, y: top, width: pageWidth, height: it.height)
            guard frame.intersects(dirty), let img = it.image else { continue }
            ctx.saveGState()
            ctx.translateBy(x: frame.minX, y: frame.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(origin: .zero, size: frame.size))
            ctx.restoreGState()
            for (r, color) in marks {
                let rr = r.offsetBy(dx: x, dy: top - it.top).insetBy(dx: -1, dy: 0)
                guard rr.maxY > top, rr.minY < top + it.height else { continue }
                if color == "hit" {
                    // The opened search result, as in Flip: a light fill inside an accent outline.
                    let box = NSBezierPath(rect: r.offsetBy(dx: x, dy: top - it.top).insetBy(dx: -2, dy: 1))
                    accent.withAlphaComponent(0.16).setFill()
                    box.fill()
                    accent.setStroke()
                    box.lineWidth = 1.5
                    box.stroke()
                    continue
                }
                NSColor(InkTheme.highlight(color)).withAlphaComponent(dark ? 0.45 : 0.38).setFill()
                rr.fill(using: .sourceOver)
            }
        }
    }

    override func mouseDown(with e: NSEvent) { downAt = convert(e.locationInWindow, from: nil) }

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        defer { downAt = nil }
        guard let d = downAt, hypot(p.x - d.x, p.y - d.y) < 5 else { return }
        let x = ((bounds.width - pageWidth) / 2).rounded()
        guard let (it, top, _) = items.last(where: { $0.1 <= p.y }), p.y < top + it.height else { return }
        onClick?(it.id, CGPoint(x: p.x - x, y: p.y - top + it.top))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { "Book text" }
}

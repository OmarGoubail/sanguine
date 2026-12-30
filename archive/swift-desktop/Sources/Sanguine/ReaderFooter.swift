import SwiftUI
import SanguineCore

/// The reader's bottom strip: the chapter on the left, the book bar in the center, the page on the right.
/// Page numbers appear only when the background count matches the layout on screen. Until then the strip
/// shows the engine's percentage. Chapters come from placed contents headings, never from spine entries.
struct ReaderFooter: View {
    @ObservedObject var model: ReaderModel
    @Environment(\.palette) var pal

    /// At most this many chapter ticks; a denser book shows none.
    private static let maxTicks = 80

    var body: some View {
        let s = FooterState(left: model.left, right: model.right, pages: model.placedPages, heading: model.footerHeading)
        GeometryReader { g in
            // The bar gives way before a label does: both sides get the room the longer of them needs, in the
            // 12 pt monospaced face (about 7.4 pt a character), and the bar keeps what is left, down to 120 pt.
            let need = 7.5 * CGFloat(max(s.chapterText.count + (s.leftText.map { $0.count + 2 } ?? 0), s.pageText.count)) + 10
            let bar = max(120, min(520, g.size.width * 0.42, g.size.width - 2 * (need + 16)))
            let side = max(0, (g.size.width - bar) / 2 - 16)
            HStack(spacing: 16) {
                chapter(s).frame(width: side, alignment: .leading)
                track(s).frame(width: bar)
                Text(s.pageText).font(Fonts.mono(12)).lineLimit(1)
                    .frame(width: side, alignment: .trailing)
                    .accessibilityLabel(s.pageSpoken)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 14)
        .frame(height: ReaderView.footerHeight)
    }

    private func chapter(_ s: FooterState) -> some View {
        // The chapter name wins over "N pages left", which goes first when both do not fit.
        let name = Text(s.chapterText).font(Fonts.mono(12)).textCase(s.named ? .uppercase : nil).lineLimit(1).truncationMode(.tail)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name.fixedSize()
                if let left = s.leftText { Text(left).font(Fonts.mono(12)).foregroundStyle(pal.muted).lineLimit(1).fixedSize() }
            }
            name
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(s.chapterSpoken)
    }

    private func track(_ s: FooterState) -> some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(pal.press).frame(height: 3)
                Rectangle().fill(pal.accent).frame(width: w * s.fraction, height: 3)
                if s.ticks.count <= Self.maxTicks {
                    ForEach(s.ticks, id: \.self) { t in
                        Rectangle().fill(pal.ink).frame(width: 1.5, height: 9).offset(x: w * t - 0.75)
                    }
                }
                Rectangle().fill(pal.accent).frame(width: 3, height: 13).offset(x: min(max(w * s.fraction - 1.5, 0), w - 3))
            }
            .frame(height: g.size.height)
        }
        .frame(height: 14)
        .accessibilityRepresentation { ProgressView("Book progress", value: s.fraction) }
    }
}

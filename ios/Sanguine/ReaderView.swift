import SwiftUI

/// The reading screen from Studio phone.html: a quiet header, the engine's page, and a centered progress footer.
/// Tap the left third for back, the middle for controls, the right third for next.
struct ReaderView: View {
    @State var model: ReaderModel
    let appearance: AppearanceStore
    /// The library server link, when paired. It only offers newer places; the page never moves by itself.
    var connection: PhoneConnection? = nil
    @State var search: SearchModel
    /// The book's highlights, shared with sync. Nil only when the library folder could not be opened.
    var highlights: HighlightStore? = nil
    /// Bumped when sync changed highlights, since the store is not observable.
    var refresh = 0
    /// Stay: sends this page as the reader's chosen place, so the other device and a later sync agree with it.
    var keepPlace: () -> Void = {}
    let close: () -> Void
    @Environment(\.displayScale) private var scale
    @State private var chrome = false
    /// Device pixels per point of the engine's page. Below the screen scale only for pages past the binding's limits.
    @State private var renderScale: CGFloat = 1
    /// The Aa sheet's draft while it is open; nil shows the saved appearance.
    @State private var previewing: Appearance?
    @State private var aa = false
    /// The offered revision the reader chose to stay away from.
    @State private var declined: Int?
    @State private var sheet: Sheet?
    private enum Sheet: String, Identifiable {
        case contents, search, highlights
        var id: String { rawValue }
    }

    private var look: Appearance { previewing ?? appearance.current }
    private var paper: Color { AppearanceSheet.color(look.paperRGB) }
    private var ink: Color { AppearanceSheet.color(look.inkRGB) }
    private var accent: Color { AppearanceSheet.color(look.accentRGB) }
    private var muted: Color { ink.opacity(0.7) }
    private var soft: Color { ink.opacity(0.08) }
    private var pageMargin: CGFloat { look.margin }
    /// The widest text line: 34 em, about 70 characters of Literata. Wider screens center one column.
    private var measure: CGFloat { 34 * look.typeSize }

    var body: some View {
        GeometryReader { outer in
            let column = min(outer.size.width, measure + 2 * pageMargin)
            VStack(spacing: 0) {
                header.frame(width: column)
                GeometryReader { geo in
                    let fit = CGSize(width: min(geo.size.width, column), height: geo.size.height)
                    pageArea(geo.size, column: column)
                        .onAppear { layout(fit) }
                        .onChange(of: geo.size) { _, size in layout(CGSize(width: min(size.width, column), height: size.height)) }
                        .onChange(of: look) { layout(fit) }
                }
                strip.frame(width: column)
                footer.frame(width: column)
            }
            .frame(maxWidth: .infinity)
        }
        .background(paper.ignoresSafeArea())
        .overlay(alignment: .top) { if chrome { controls } }
        .overlay { problemView }
        .statusBarHidden(!chrome)
        .preferredColorScheme(look.isDark ? .dark : .light)
        .animation(nil, value: chrome)
        .sheet(isPresented: $aa, onDismiss: { previewing = nil }) {
            AppearanceSheet(store: appearance, preview: { previewing = $0 }, done: { aa = false })
        }
        .sheet(item: $sheet) { which in
            Group {
                switch which {
                // Contents and Search draw in Studio's Blood colours, so the system parts of the sheet match them.
                case .contents:
                    ContentsSheet(items: model.contents, current: model.chapterIndex,
                                  pick: { go(.contents($0)) }, close: { sheet = nil })
                        .preferredColorScheme(.light).presentationBackground(Ink.paper)
                case .search:
                    SearchSheet(model: search, pick: { go(.match($0)) }, close: { sheet = nil })
                        .preferredColorScheme(.light).presentationBackground(Ink.paper)
                case .highlights:
                    if let highlights {
                        NavigationStack {
                            HighlightsList(digest: model.digest, store: highlights, go: { go(.progress($0)) },
                                           onSave: queueSave, onDelete: queueDelete, refresh: refresh, look: look)
                                .navigationTitle("Highlights").navigationBarTitleDisplayMode(.inline)
                                .toolbar { Button("Done") { sheet = nil }.tint(accent).accessibilityIdentifier("hl-done") }
                        }
                        .preferredColorScheme(look.isDark ? .dark : .light)
                        .presentationBackground(paper)
                    }
                }
            }
            .presentationDetents([.large])
            .presentationCornerRadius(0)
            .presentationDragIndicator(.hidden)
        }
        .onDisappear {
            search.close()
            model.close()
        }
    }

    /// A deliberate jump from a sheet: close the sheet and the controls, so the new page shows.
    private func go(_ target: JumpTarget) {
        sheet = nil
        chrome = false
        model.jump(target)
    }

    /// The layer and the list have already written the store; these only queue the change for the server.
    private func queueSave(_ h: Highlight) { connection?.queueHighlight(model.digest, highlight: h) }
    private func queueDelete(_ id: String) { connection?.queueDeletion(model.digest, id: id) }

    /// Reflows to the shown appearance. The model resizes without saving the position.
    private func layout(_ size: CGSize) {
        guard let fit = PageSettings.fitting(size, screenScale: scale, typeSize: look.typeSize, margin: look.margin,
                                             family: look.family, leading: look.leading, justify: look.justify) else { return }
        renderScale = fit.1
        model.layout(fit.0)
    }

    // MARK: Page

    @ViewBuilder
    private func pageArea(_ size: CGSize, column: CGFloat) -> some View {
        ZStack {
            paper
            if let image = model.page?.image(paper: look.paperRGB, ink: look.inkRGB) {
                Image(decorative: image, scale: renderScale)
                    .interpolation(renderScale == scale ? .none : .high)
                    .resizable()
                    .frame(width: CGFloat(image.width) / renderScale, height: CGFloat(image.height) / renderScale)
                    .overlay {
                        if let page = model.page, let cells = model.mark?.cells(on: page), !cells.isEmpty {
                            MarkOverlay(cells: cells, scale: renderScale, color: accent)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let highlights {
                            HighlightLayer(reader: model, store: highlights, pixelScale: renderScale,
                                           onSave: queueSave, onDelete: queueDelete, refresh: refresh, look: look)
                        }
                    }
                    .frame(width: column, height: size.height, alignment: .topLeading)
                    .frame(width: size.width, height: size.height)
            } else if model.problem == nil {
                ProgressView().tint(muted).accessibilityLabel("Opening the book")
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { point in
            if point.x < size.width / 3 { model.turn(forward: false) }
            else if point.x > size.width * 2 / 3 { model.turn(forward: true) }
            else { chrome.toggle() }
        }
        .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
            let dx = drag.translation.width
            guard abs(dx) > abs(drag.translation.height) else { return }
            model.turn(forward: dx < 0)
        })
        .accessibilityElement()
        .accessibilityIdentifier("page")
        .accessibilityLabel(model.page?.text.isEmpty == false ? model.page!.text : "Page")
        .accessibilityHint("Tap the left third for back, the middle for controls, the right third for next.")
        .accessibilityAction { chrome.toggle() }
        .accessibilityAction(named: "Next page") { model.turn(forward: true) }
        .accessibilityAction(named: "Previous page") { model.turn(forward: false) }
        .accessibilityScrollAction { edge in
            switch edge {
            case .trailing, .bottom: model.turn(forward: true)
            default: model.turn(forward: false)
            }
        }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(spacing: 10) {
            Text(model.chapter.uppercased()).tracking(1).lineLimit(1)
            Spacer(minLength: 8)
            Text(model.title).lineLimit(1)
        }
        .font(Ink.mono(11))
        .foregroundStyle(muted)
        .padding(.horizontal, pageMargin)
        .frame(height: 30)
        .accessibilityHidden(true)
    }

    /// Studio's footer: how much of the book is read, a bar, and pages left in the chapter when the engine
    /// counted them for this layout. VoiceOver reads it as one element that includes the chapter,
    /// because the header is hidden from VoiceOver.
    private var footer: some View {
        let fraction = model.page?.percentage ?? 0
        return HStack(spacing: 12) {
            Text(edgeText ?? readText)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) {
                Rectangle().fill(soft)
                Rectangle().fill(ink).frame(width: 110 * fraction)
            }
            .frame(width: 110, height: 3)
            ViewThatFits {
                ForEach(leftTexts, id: \.self) { Text($0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(Ink.mono(11))
        .monospacedDigit()
        .foregroundStyle(muted)
        .lineLimit(1)
        .padding(.horizontal, pageMargin)
        .frame(height: 30)
        .opacity(model.page == nil ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("progress")
        .accessibilityLabel("Progress")
        .accessibilityValue(spokenProgress)
    }

    /// "12% read", or "<1% read" once the reader is past the first page of a long book.
    private var readText: String {
        let fraction = model.page?.percentage ?? 0
        let percent = Int((fraction * 100).rounded(.down))
        return percent == 0 && fraction > 0 ? "<1% read" : "\(percent)% read"
    }

    /// Longest first; the footer shows the first that fits. Empty without a verified count.
    private var leftTexts: [String] {
        switch model.pagesLeft {
        case nil: return [""]
        case 0: return ["Last page of chapter", "End of chapter"]
        case 1: return ["1 page left in chapter", "1 page left", "1 left"]
        case let n?: return ["\(n) pages left in chapter", "\(n) pages left", "\(n) left"]
        }
    }

    private var spokenProgress: String {
        var parts: [String] = []
        if !model.chapter.isEmpty { parts.append(model.chapter) }
        if let edge = edgeText { parts.append(edge) }
        parts.append(readText.replacingOccurrences(of: "<1%", with: "Less than 1 percent").replacingOccurrences(of: "%", with: " percent"))
        if let n = model.pagesLeft {
            parts.append(n == 0 ? "Last page of the chapter" : "\(n) \(n == 1 ? "page" : "pages") left in the chapter")
        }
        return parts.joined(separator: ". ")
    }

    private var edgeText: String? {
        switch model.atEdge {
        case .start: return "Start of book"
        case .end: return "End of book"
        case nil: return nil
        }
    }

    // MARK: Offers and notices

    /// A newer place from another device, a refused jump, or the way back after a jump. It sits above the footer and
    /// takes its height from the page, which reflows from the same first character, so no line is hidden under it.
    @ViewBuilder
    private var strip: some View {
        if let offer, let progress = offer.progress {
            HStack(spacing: 8) {
                Text(offerText(offer)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                Button("Go there") { model.go(to: progress) }
                    .foregroundStyle(accent).frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("offer-go")
                Button("Stay") { declined = offer.revision; keepPlace() }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("offer-stay")
            }
            .modifier(StripStyle(ink: ink, paper: paper, margin: pageMargin))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offer")
        } else if let why = model.jumpRefused {
            ReaderNotice(text: "\(why) Your place is unchanged.", paper: paper, ink: ink).padding(.vertical, 6)
        } else if let back = model.returnPassage {
            ReturnStrip(passage: back, back: model.returnToPassage, drop: model.dropReturn, paper: paper, ink: ink, accent: accent).padding(.vertical, 6)
        }
    }

    private var offer: ProgressHead? {
        guard let head = connection?.offeredPosition, head.revision != declined, head.progress != model.page?.progress
        else { return nil }
        return head
    }

    /// The head's device field can be an opaque ID, so the strip does not name the device.
    private func offerText(_ head: ProgressHead) -> String {
        guard let pct = head.percentage else { return "A newer place from another device." }
        return "Another device is at \(Int((pct * 100).rounded(.down)))%."
    }

    // MARK: Controls and problems

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: close) {
                    Label("Library", systemImage: "chevron.left")
                        .font(.headline)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, Ink.margin)
                }
                .foregroundStyle(accent)
                .accessibilityIdentifier("library")
                Text(model.title).font(Ink.serif(17)).foregroundStyle(ink).lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                Group {
                    tool("magnifyingglass", "Search this book", "search") { sheet = .search }
                    tool("list.bullet", "Contents", "contents") { sheet = .contents }
                    if highlights != nil {
                        tool("highlighter", "Highlights", "highlights") { sheet = .highlights }
                    }
                    Button { chrome = false; aa = true } label: {
                        Text("Aa").font(Ink.serif(20)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Text and page")
                    .accessibilityIdentifier("aa")
                }
                .foregroundStyle(accent)
                .padding(.trailing, 2)
            }
            .padding(.trailing, Ink.margin - 8)
            .frame(minHeight: 52)
            Rectangle().fill(ink).frame(height: Ink.rule)
        }
        .background(paper.ignoresSafeArea(edges: .top))
    }

    private func tool(_ symbol: String, _ label: String, _ id: String, run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).font(.headline).frame(width: 44, height: 44) }
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var problemView: some View {
        switch model.problem {
        case .savedPlaceRefused:
            ProblemCard(title: "This place is not in this copy",
                        message: "The saved position belongs to different text. It stays saved. Sanguine does not guess another place.",
                        detail: nil, action: "Start from the beginning", run: model.startOver, close: close)
        case .failed(let why):
            if model.page == nil {
                ProblemCard(title: "The book could not be opened", message: "Your saved place is unchanged.",
                            detail: why, action: "Try again", run: model.retry, close: close)
            } else {
                ProblemCard(title: "This page could not be drawn",
                            message: "Your place is kept. Try again reopens the last page shown.",
                            detail: why, action: "Try again", run: model.retry, close: close)
            }
        case nil:
            EmptyView()
        }
    }
}

private struct StripStyle: ViewModifier {
    let ink: Color
    let paper: Color
    let margin: CGFloat

    func body(content: Content) -> some View {
        content
            .font(Ink.mono(12))
            .foregroundStyle(ink)
            .padding(.horizontal, margin)
            .frame(minHeight: 44)
            .background(paper)
            .overlay(alignment: .top) { Rectangle().fill(ink).frame(height: Ink.hair) }
    }
}

private struct ProblemCard: View {
    let title: String
    let message: String
    let detail: String?
    let action: String
    let run: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(Ink.serif(24)).foregroundStyle(Ink.red).accessibilityAddTraits(.isHeader)
            Text(message).foregroundStyle(Ink.ink)
            if let detail { Text(detail).font(Ink.mono(12)).foregroundStyle(Ink.muted).lineLimit(3) }
            Button(action, action: run).buttonStyle(PrimaryButtonStyle())
            Button("Back to Library", action: close).buttonStyle(OutlineButtonStyle())
        }
        .padding(Ink.margin)
        .background(Ink.paper)
        .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.rule))
        .padding(Ink.margin)
        .frame(maxHeight: .infinity)
        .background(Ink.paper.opacity(0.9).ignoresSafeArea())
    }
}

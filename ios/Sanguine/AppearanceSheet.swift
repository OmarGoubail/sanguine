import SwiftUI

/// Studio phone.html's Aa sheet: text and page settings for all books, shown over a live page.
///
/// - Every change calls `preview` with the draft, so the page behind reflows; nothing is saved.
/// - Done saves the draft. Cancel, swiping the sheet away, or any other close restores the original
///   through `preview` and leaves the saved file unchanged.
/// - The sheet wears the draft's theme, so a theme change recolors it with the page.
struct AppearanceSheet: View {
    let store: AppearanceStore
    let preview: (Appearance) -> Void
    let done: () -> Void

    @State private var original: Appearance
    @State private var draft: Appearance
    @State private var finished = false
    @State private var more = false

    init(store: AppearanceStore, preview: @escaping (Appearance) -> Void, done: @escaping () -> Void) {
        self.store = store
        self.preview = preview
        self.done = done
        _original = State(initialValue: store.current)
        _draft = State(initialValue: store.current)
    }

    private var paper: Color { Self.color(draft.paperRGB) }
    private var ink: Color { Self.color(draft.inkRGB) }
    private var accent: Color { Self.color(draft.accentRGB) }
    private var muted: Color { ink.opacity(0.7) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(ink).frame(height: Ink.hair)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    group("Text")
                    sizeControl
                    fontControl
                    DisclosureGroup(isExpanded: $more) {
                        VStack(alignment: .leading, spacing: 0) {
                            spacingControl
                            marginControl
                            alignControl
                        }
                    } label: {
                        Text("More text options").font(.subheadline.weight(.semibold)).foregroundStyle(ink)
                    }
                    .tint(accent)
                    .padding(.top, 14)
                    .accessibilityIdentifier("aa.more")
                    group("Look")
                    themeControl
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            Rectangle().fill(ink).frame(height: Ink.hair)
            footer
        }
        .foregroundStyle(ink)
        .background(paper.ignoresSafeArea())
        .overlay(alignment: .top) { Rectangle().fill(ink).frame(height: Ink.rule) }
        .preferredColorScheme(draft.isDark ? .dark : .light)
        .presentationDetents([.fraction(0.62), .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.62)))
        .presentationCornerRadius(0)
        .presentationBackground(paper)
        .onChange(of: draft) { _, value in preview(value) }
        .onDisappear { if !finished { finished = true; preview(original) } }
    }

    // MARK: Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Aa · Text and page")
                .font(Ink.serif(21))
                .foregroundStyle(accent)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("aa.sheet")
            Text(draft == .standard ? "All books use the defaults" : "All books use these settings")
                .font(Ink.mono(11))
                .foregroundStyle(muted)
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button("Cancel", action: cancel)
                    .buttonStyle(SheetOutline(ink: ink, paper: paper))
                    .accessibilityIdentifier("aa.cancel")
                Button("Done", action: confirm)
                    .buttonStyle(SheetSolid(fill: accent, text: paper, pressed: ink))
                    .accessibilityIdentifier("aa.done")
            }
            Button("Reset to defaults") { draft = .standard }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .frame(minHeight: 44)
                .disabled(draft == .standard)
                .opacity(draft == .standard ? 0.45 : 1)
                .accessibilityHint("Shows the default settings. Done keeps them; Cancel goes back.")
                .accessibilityIdentifier("aa.reset")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        preview(original)
        done()
    }

    private func confirm() {
        guard !finished else { return }
        finished = true
        store.current = draft
        store.save()
        done()
    }

    // MARK: Controls

    private var sizeControl: some View {
        control("Text size", help: "\(Int(draft.typeSize)) pt. Larger text puts fewer words on each page.") {
            HStack(spacing: 0) {
                stepButton("A−", label: "Smaller text", by: -1)
                Text("\(Int(draft.typeSize)) pt")
                    .font(Ink.mono(14, .semibold))
                    .monospacedDigit()
                    .frame(width: 70, height: 44)
                    .overlay(alignment: .leading) { Rectangle().fill(ink).frame(width: Ink.hair) }
                    .overlay(alignment: .trailing) { Rectangle().fill(ink).frame(width: Ink.hair) }
                    .accessibilityHidden(true)
                stepButton("A+", label: "Larger text", by: 1)
            }
            .overlay(Rectangle().stroke(ink, lineWidth: Ink.hair))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Text size")
            .accessibilityValue("\(Int(draft.typeSize)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(1)
                case .decrement: step(-1)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("aa.size")
        }
    }

    private func stepButton(_ title: String, label: String, by delta: Double) -> some View {
        let next = draft.typeSize + delta
        let enabled = Appearance.typeSizes.contains(next)
        return Button { step(delta) } label: {
            Text(title).font(Ink.serif(20)).frame(width: 52, height: 44).contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
        .accessibilityIdentifier(delta > 0 ? "aa.larger" : "aa.smaller")
    }

    private func step(_ delta: Double) {
        let next = draft.typeSize + delta
        if Appearance.typeSizes.contains(next) { draft.typeSize = next }
    }

    private var fontControl: some View {
        let sans = Appearance.sansAvailable
        let help = draft.family == "sans"
            ? "Sans: no serifs; some readers find it easier at small sizes."
            : sans ? "Literata: the Sanguine book face, made for long reading."
                   : "Literata: the Sanguine book face. Sans is not in this build."
        return control("Font", help: help) {
            segments([("Literata", "serif"), ("Sans", "sans")], selected: draft.family, id: "aa.font",
                     disabled: sans ? [] : ["sans"]) { draft.family = $0 }
        }
    }

    private var spacingControl: some View {
        let name = Appearance.spacings.first { $0.leading == draft.leading }?.name
        let help = ["Tight": "Tight: more lines per page.", "Normal": "Normal.", "Loose": "Loose: more space between lines."]
        return control("Line spacing", help: name.flatMap { help[$0] } ?? String(format: "%.2f× the text size.", draft.leading)) {
            segments(Appearance.spacings.map { ($0.name, $0.leading) }, selected: draft.leading, id: "aa.spacing") {
                draft.leading = $0
            }
        }
    }

    private var marginControl: some View {
        let name = Appearance.margins.first { $0.points == draft.margin }?.name
        let help = ["Narrow": "Narrow: more words per line.", "Medium": "Medium.", "Wide": "Wide: shorter lines and more white space."]
        return control("Margins", help: name.flatMap { help[$0] } ?? "\(Int(draft.margin)) pt on each side.") {
            segments(Appearance.margins.map { ($0.name, $0.points) }, selected: draft.margin, id: "aa.margins") {
                draft.margin = $0
            }
        }
    }

    private var alignControl: some View {
        control("Alignment", help: draft.justify ? "Justified: straight right edge; spaces between words change."
                                                 : "Left: even spaces between words.") {
            segments([("Left", false), ("Justified", true)], selected: draft.justify, id: "aa.align") { draft.justify = $0 }
        }
    }

    private var themeControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Theme").font(.body.weight(.semibold))
                Spacer()
                Text(draft.theme.name).font(Ink.mono(11)).foregroundStyle(muted)
            }
            let themes = Appearance.Theme.allCases
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: themes.count, by: 4)), id: \.self) { row in
                    GridRow {
                        ForEach(row..<min(row + 4, themes.count), id: \.self) { swatch(themes[$0]) }
                    }
                }
            }
            .padding(3)
        }
        .padding(.top, 12)
    }

    private func swatch(_ theme: Appearance.Theme) -> some View {
        var look = draft
        look.theme = theme
        let on = draft.theme == theme
        return Button { draft.theme = theme } label: {
            VStack(spacing: 2) {
                Text("Aa").font(Ink.serif(20))
                Text(theme.name).font(Ink.mono(9, .semibold))
            }
            .foregroundStyle(Self.color(look.accentRGB))
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(Self.color(look.paperRGB))
            .overlay(Rectangle().stroke(Self.color(look.inkRGB), lineWidth: Ink.hair))
            .padding(on ? 2 : 0)
            .overlay(Rectangle().stroke(on ? accent : .clear, lineWidth: Ink.rule))
        }
        .accessibilityLabel("\(theme.name) theme")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("aa.theme.\(theme.rawValue)")
    }

    // MARK: Building blocks

    private func group(_ title: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased()).font(Ink.mono(12, .bold)).tracking(1).foregroundStyle(accent)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("ALL BOOKS").font(Ink.mono(10, .semibold)).tracking(0.6).foregroundStyle(muted)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .overlay(Rectangle().stroke(muted, lineWidth: Ink.hair))
        }
        .padding(.top, 16)
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) { Rectangle().fill(ink.opacity(0.25)).frame(height: Ink.hair) }
    }

    private func control<C: View>(_ title: String, help: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(title).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    content()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.body.weight(.semibold))
                    content()
                }
            }
            Text(help).font(.footnote).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 12)
    }

    private func segments<V: Equatable>(_ options: [(String, V)], selected: V, id: String, disabled: [V] = [],
                                        set: @escaping (V) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                let on = option.1 == selected
                let off = disabled.contains(option.1)
                Button { set(option.1) } label: {
                    Text(option.0)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 64, maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 6)
                        .foregroundStyle(on ? paper : ink)
                        .background(on ? accent : .clear)
                        .contentShape(Rectangle())
                }
                .disabled(off)
                .opacity(off ? 0.4 : 1)
                .overlay(alignment: .leading) { if i > 0 { Rectangle().fill(ink).frame(width: Ink.hair) } }
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("\(id).\(option.0)")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .overlay(Rectangle().stroke(ink, lineWidth: Ink.hair))
        .accessibilityElement(children: .contain)
    }

    static func color(_ c: Appearance.RGB) -> Color {
        Color(red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255)
    }
}

private struct SheetOutline: ButtonStyle {
    let ink: Color, paper: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(ink)
            .background(configuration.isPressed ? ink.opacity(0.08) : paper)
            .overlay(Rectangle().stroke(ink, lineWidth: Ink.hair))
    }
}

private struct SheetSolid: ButtonStyle {
    let fill: Color, text: Color, pressed: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(text)
            .background(configuration.isPressed ? pressed : fill)
    }
}

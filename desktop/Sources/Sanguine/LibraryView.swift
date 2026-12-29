import SwiftUI
import UniformTypeIdentifiers
import SanguineCore

/// Ink's desktop library: a ruled sidebar with Reading, Covers and Index.
struct LibraryView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal
    @State private var query = ""
    @State private var order = "Recent"
    @State private var dropping = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(pal.ink).frame(width: pal.rule)
            VStack(spacing: 0) {
                mast
                if app.libraryView != "home" { tools }
                ScrollView { content.padding(.horizontal, 32).padding(.bottom, 24) }
            }
        }
        .background(pal.paper)
        .foregroundStyle(pal.ink)
        .overlay { if dropping { RoundedRectangle(cornerRadius: pal.radius).stroke(pal.accent, lineWidth: 4).padding(8) } }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let item = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier),
                       let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                app.importFiles(urls, openFirst: urls.count == 1)
            }
            return true
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Sanguine").font(Fonts.serif(30, bold: true)).tracking(-1.2).foregroundStyle(pal.accent)
                .padding(.leading, 22).frame(height: 64, alignment: .center)
            Rectangle().fill(pal.ink).frame(height: pal.rule)
            nav("home", "books.vertical", "Reading")
            nav("grid", "square.grid.3x3", "Covers")
            nav("list", "list.bullet", "Index")
            Spacer()
            Button { app.chooseFiles() } label: {
                HStack { Image(systemName: "plus"); Text("Open EPUB…") }.font(Fonts.ui(13, bold: true))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .foregroundStyle(pal.paper).background(pal.accent, in: RoundedRectangle(cornerRadius: pal.radius))
            }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.bottom, 14)
            Rectangle().fill(pal.ink).frame(height: 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.client == nil ? "LOCAL LIBRARY" : "LIBRARY SERVER").font(Fonts.mono(11, bold: true)).tracking(1)
                if let c = app.client { Text(c.config.url.host ?? "").font(Fonts.mono(11)).foregroundStyle(pal.muted) }
                Text(app.client == nil ? "Files on this Mac" : app.syncStatus).font(Fonts.mono(11)).foregroundStyle(pal.muted)
                if app.client != nil {
                    Button("Sync now") { Task { await app.syncNow(catalog: true) } }.buttonStyle(.plain).font(Fonts.mono(11, bold: true)).underline()
                }
            }
            .padding(18)
        }
        .frame(width: 215)
    }

    private func nav(_ key: String, _ icon: String, _ label: String) -> some View {
        let on = app.libraryView == key
        return Button { app.libraryView = key } label: {
            HStack(spacing: 16) {
                Image(systemName: icon).frame(width: 20)
                Text(label).font(Fonts.mono(13, bold: true)).textCase(.uppercase).tracking(1)
                Spacer()
            }
            .padding(.leading, 22)
            .frame(height: 60)
            .contentShape(Rectangle())
            .background(on ? pal.accent : .clear)
            .foregroundStyle(on ? pal.paper : pal.ink)
            .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var mast: some View {
        HStack {
            Text("Library").font(Fonts.serif(34, bold: true)).tracking(-1.5).foregroundStyle(pal.accent)
            Spacer()
            if let b = app.busy { Text(b).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.trailing, 18) }
        }
        .padding(.leading, 32)
        .frame(height: 64)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: pal.rule) }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass").padding(.leading, 32).foregroundStyle(pal.muted)
            TextField("", text: $query, prompt: Text("Title or author").foregroundStyle(pal.muted))
                .textFieldStyle(.plain).font(Fonts.ui(15)).padding(.horizontal, 12)
            Rectangle().fill(pal.ink).frame(width: 1)
            Menu {
                ForEach(["Recent", "Title", "Author", "Progress"], id: \.self) { o in Button(o) { order = o } }
            } label: {
                HStack { Text(order).font(Fonts.ui(14, bold: true)); Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)) }
                    .foregroundStyle(pal.ink)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.horizontal, 18)
        }
        .frame(height: 48)
        .overlay(alignment: .bottom) { Rectangle().fill(pal.ink).frame(height: 1) }
    }

    private var filtered: [LibraryItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var items = app.items.filter { q.isEmpty || "\($0.title) \($0.author)".lowercased().contains(q) }
        switch order {
        case "Title": items.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case "Author": items.sort { $0.author.localizedCaseInsensitiveCompare($1.author) == .orderedAscending }
        case "Progress": items.sort { ($0.percentage ?? -1) > ($1.percentage ?? -1) }
        default: items.sort { ($0.local?.opened ?? $0.local?.added ?? .distantPast) > ($1.local?.opened ?? $1.local?.added ?? .distantPast) }
        }
        return items
    }

    @ViewBuilder private var content: some View {
        if app.items.isEmpty {
            VStack(spacing: 16) {
                Text("No books yet").font(Fonts.serif(28, bold: true))
                Text("Open an EPUB with ⌘O or drop it here. Sanguine keeps an unchanged copy and remembers your place.")
                    .font(Fonts.ui(14)).foregroundStyle(pal.muted).multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            .frame(maxWidth: .infinity).padding(.top, 120)
        } else if app.libraryView == "home" {
            home
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("\(filtered.count) \(filtered.count == 1 ? "book" : "books")").font(Fonts.mono(12, bold: true)).textCase(.uppercase)
                    Spacer()
                    if !query.isEmpty { Button("Show all") { query = "" }.buttonStyle(.plain).font(Fonts.mono(12, bold: true)).underline() }
                }
                .frame(height: 46)
                if filtered.isEmpty { Text("No books match.").font(Fonts.ui(14)).foregroundStyle(pal.muted) }
                if app.libraryView == "grid" {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: 5), alignment: .leading, spacing: 18) {
                        ForEach(filtered) { cover($0) }
                    }
                } else {
                    ForEach(Array(filtered.enumerated()), id: \.element.id) { i, item in row(item, index: i) }
                }
            }
        }
    }

    private var home: some View {
        let current = app.recent.first ?? app.items.first!
        let others = app.items.filter { $0.id != current.id }
        return HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                section("Continue reading", detail: pct(current))
                Button { app.open(current) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Jacket(item: current).frame(width: 212).padding(.bottom, 20)
                        Text(current.title).font(Fonts.serif(34, bold: true)).tracking(-0.8).lineLimit(3).multilineTextAlignment(.leading)
                        Text(current.author).font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.top, 6)
                        Text(status(current)).font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 18)
                        HStack {
                            Text(current.local == nil ? "Download" : (current.percentage ?? 0) > 0 ? "Resume" : "Start reading")
                            Spacer()
                            Image(systemName: "arrow.right")
                        }
                        .font(Fonts.ui(14, bold: true)).padding(.horizontal, 14).frame(height: 43)
                        .foregroundStyle(pal.paper).background(pal.accent, in: RoundedRectangle(cornerRadius: pal.radius))
                        .padding(.top, 15)
                    }
                    .frame(maxWidth: 340, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            .frame(width: 340, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(pal.ink).frame(height: pal.rule)
                section("Library", detail: "\(app.items.count) books")
                ForEach(Array(others.enumerated()), id: \.element.id) { i, item in row(item, index: i) }
            }
        }
        .padding(.top, 28)
    }

    private func section(_ title: String, detail: String) -> some View {
        HStack {
            Text(title).font(Fonts.mono(12, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.accent)
            Spacer()
            Text(detail).font(Fonts.mono(12)).foregroundStyle(pal.muted)
        }
        .frame(height: 44)
    }

    private func pct(_ item: LibraryItem) -> String {
        guard let p = item.percentage else { return item.local == nil ? "On server" : "Unread" }
        return "\(Int((p * 100).rounded()))%"
    }

    private func status(_ item: LibraryItem) -> String {
        var parts: [String] = []
        if item.local == nil { parts.append("On the server · not downloaded") }
        else if item.server != nil { parts.append("Synced copy") } else { parts.append("On this Mac") }
        if app.conflict(for: item) != nil { parts.append("Choose a position") }
        if item.local != nil { parts.append(pct(item)) }
        return parts.joined(separator: " · ")
    }

    private func cover(_ item: LibraryItem) -> some View {
        Button { app.open(item) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Jacket(item: item)
                HStack(spacing: 7) {
                    if let p = item.percentage {
                        ZStack(alignment: .leading) {
                            Rectangle().stroke(pal.ink, lineWidth: 1)
                            GeometryReader { g in Rectangle().fill(pal.accent).frame(width: g.size.width * p) }
                        }
                        .frame(height: 6)
                    }
                    Text(pct(item)).font(Fonts.mono(12)).foregroundStyle(pal.muted)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title), \(item.author), \(pct(item))")
    }

    private func row(_ item: LibraryItem, index: Int) -> some View {
        Button { app.open(item) } label: {
            HStack(spacing: 12) {
                Text(String(format: "%02d", index + 1)).font(Fonts.mono(12)).foregroundStyle(pal.muted)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(Fonts.serif(20, bold: true)).lineLimit(1)
                    Text(item.author).font(Fonts.ui(13)).foregroundStyle(pal.muted).lineLimit(1)
                }
                Spacer()
                if app.conflict(for: item) != nil {
                    Text("CHOOSE").font(Fonts.mono(11, bold: true)).padding(.horizontal, 6).padding(.vertical, 3)
                        .foregroundStyle(pal.paper).background(pal.accent)
                }
                Image(systemName: item.local == nil ? "icloud.and.arrow.down" : (item.server != nil ? "arrow.triangle.2.circlepath" : "laptopcomputer"))
                    .foregroundStyle(pal.muted)
                Text(pct(item)).font(Fonts.mono(12)).foregroundStyle(pal.muted).frame(minWidth: 70, alignment: .trailing)
                Image(systemName: "chevron.right")
            }
            .frame(minHeight: 74)
            .contentShape(Rectangle())
            .overlay(alignment: .top) { Rectangle().fill(pal.ink).frame(height: 1) }
        }
        .buttonStyle(.plain)
    }
}

/// A recolorable jacket in Ink's style. The original cover stays in the EPUB, untouched.
struct Jacket: View {
    let item: LibraryItem
    @Environment(\.palette) var pal

    var body: some View {
        let seed = Int(item.digest.prefix(2), radix: 16) ?? 0
        let inverted = seed % 3 == 1
        let fg = inverted ? pal.paper : pal.accent
        let bg = inverted ? pal.ink : pal.paper
        return Canvas { ctx, size in
            let w = size.width, h = size.height
            ctx.stroke(Path(CGRect(x: w * 0.043, y: w * 0.043, width: w * 0.914, height: h - w * 0.086)), with: .color(fg), lineWidth: 1)
            let art = CGRect(x: 0, y: h * 0.5, width: w, height: h * 0.5)
            switch seed % 4 {
            case 0:
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.42, y: art.minY + 4, width: w * 0.38, height: w * 0.38)), with: .color(fg))
                for i in 0..<7 {
                    var p = Path()
                    let y = art.minY + art.height * (0.45 + Double(i) * 0.07)
                    p.move(to: CGPoint(x: 0, y: y)); p.addCurve(to: CGPoint(x: w, y: y), control1: CGPoint(x: w * 0.3, y: y - 12), control2: CGPoint(x: w * 0.6, y: y + 12))
                    ctx.stroke(p, with: .color(fg), lineWidth: 1.5)
                }
            case 1:
                for i in 0..<7 {
                    let bh = art.height * (0.45 + Double(i % 2) * 0.35)
                    ctx.fill(Path(CGRect(x: Double(i) * w / 7, y: h - bh, width: w / 10, height: bh)), with: .color(fg))
                }
            case 2:
                for i in 0..<12 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: w * 0.2 + Double(i) * w * 0.035, y: art.minY + 6, width: w * 0.4, height: w * 0.4)), with: .color(fg), lineWidth: 1.5)
                }
            default:
                for i in 0..<3 {
                    var p = Path()
                    let x = Double(i) * w / 3 + 3
                    p.move(to: CGPoint(x: x, y: h - 6)); p.addLine(to: CGPoint(x: x, y: art.minY + 40))
                    p.addQuadCurve(to: CGPoint(x: x + w / 6.5, y: art.minY + 6), control: CGPoint(x: x, y: art.minY + 20))
                    p.addQuadCurve(to: CGPoint(x: x + w / 3.3, y: art.minY + 40), control: CGPoint(x: x + w / 3.3, y: art.minY + 20))
                    p.addLine(to: CGPoint(x: x + w / 3.3, y: h - 6)); p.closeSubpath()
                    ctx.fill(p, with: .color(fg))
                }
            }
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                Text(item.author).font(.custom("Literata-Regular", size: 9)).lineLimit(1)
                Text(item.title).font(.custom("Literata-Bold", size: 15)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.6)
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 12).padding(.top, 14)
        }
        .aspectRatio(140 / 208, contentMode: .fit)
        .background(bg)
        .overlay(Rectangle().stroke(pal.ink, lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// Two positions for the same book: the reader picks one before reading.
struct ChooseView: View {
    let record: BookRecord
    @EnvironmentObject var app: AppModel
    @Environment(\.palette) var pal

    var body: some View {
        let server = app.server(for: record)
        let c = server.flatMap { app.sync?.conflicts[$0.progressID] }
        VStack(alignment: .leading, spacing: 16) {
            Text("Two reading positions").font(Fonts.serif(24, bold: true)).foregroundStyle(pal.accent)
            Text("\(record.title) moved on another device while this Mac had its own place. Nothing has been overwritten. Choose where to continue.")
                .font(Fonts.ui(13)).fixedSize(horizontal: false, vertical: true)
            if let c {
                choice("This Mac", c.minePercentage, keepMine: true)
                if let theirs = c.theirs, Position.isSanguine(theirs) {
                    choice(c.theirsDevice.map { "Other device (\($0))" } ?? "Other device", c.theirsPercentage ?? 0, keepMine: false)
                } else if c.theirs != nil {
                    Text("The other position uses another reader's format and cannot be opened here.").font(Fonts.ui(12)).foregroundStyle(pal.muted)
                }
            }
            HStack { Spacer(); Button("Not now") { app.choosing = nil }.buttonStyle(.plain).underline() }
        }
        .padding(24)
        .frame(width: 440)
        .background(pal.paper)
        .foregroundStyle(pal.ink)
    }

    private func choice(_ label: String, _ pct: Double, keepMine: Bool) -> some View {
        Button { app.resolve(record, keepMine: keepMine) } label: {
            HStack {
                Text(label).font(Fonts.ui(14, bold: true))
                Spacer()
                Text(String(format: "%.1f%%", pct * 100)).font(Fonts.mono(13))
                Image(systemName: "arrow.right")
            }
            .padding(.horizontal, 14).frame(height: 46)
            .overlay(RoundedRectangle(cornerRadius: pal.radius).stroke(pal.ink, lineWidth: pal.rule))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

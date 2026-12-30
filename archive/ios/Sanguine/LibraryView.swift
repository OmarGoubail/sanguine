import SwiftUI
import UniformTypeIdentifiers

/// The library home from Studio phone.html: the book to continue, then every other book. Add is the only toolbar action.
struct LibraryView: View {
    @Bindable var app: AppModel
    @State private var picking = false
    @State private var pairing = false
    @State private var downloading: Set<Int> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = app.storeError {
                Text(error).padding(Ink.margin).foregroundStyle(Ink.red)
                Spacer()
            } else if app.books.isEmpty && app.remoteOnly.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let book = app.continueBook { continueSection(book) }
                        if !app.otherBooks.isEmpty { listSection }
                        if !app.remoteOnly.isEmpty { serverSection }
                    }
                    .padding(.horizontal, Ink.margin)
                    .padding(.bottom, 32)
                }
            }
        }
        .background(Ink.paper.ignoresSafeArea())
        .foregroundStyle(Ink.ink)
        .refreshable { await app.connection?.sync() }
        .fullScreenCover(isPresented: $pairing) {
            if let connection = app.connection { PairingView(connection: connection) { pairing = false } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.epub, .item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { app.importFiles(urls) }
        }
        .sheet(isPresented: Binding(get: { app.importResults != nil }, set: { if !$0 { app.importResults = nil } })) {
            ImportSummary(app: app)
                .presentationDetents([.large])
                .presentationCornerRadius(0)
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Library")
                    .font(Ink.serif(36, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(Ink.red)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Rectangle().fill(Ink.ink).frame(width: Ink.hair)
                Button { pairing = true } label: {
                    Image(systemName: serverIcon).font(.title2.weight(.regular))
                        .frame(width: 56, height: 56)
                }
                .accessibilityLabel("Library server")
                .accessibilityValue(app.connection?.status ?? "")
                .accessibilityIdentifier("server")
                Rectangle().fill(Ink.ink).frame(width: Ink.hair)
                Button { picking = true } label: {
                    Image(systemName: "plus").font(.title2.weight(.regular))
                        .frame(width: 56, height: 56)
                }
                .accessibilityLabel("Add books from Files")
                .accessibilityIdentifier("add")
            }
            .padding(.leading, Ink.margin)
            .frame(height: 56)
            Rectangle().fill(Ink.ink).frame(height: Ink.rule)
            if let connection = app.connection, connection.libraryName != nil || connection.revoked {
                Text(statusText(connection))
                    .font(Ink.mono(11)).foregroundStyle(connection.revoked ? Ink.red : Ink.muted)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Ink.margin).padding(.vertical, 6)
                    .accessibilityIdentifier("sync-status")
            }
        }
    }

    private var serverIcon: String {
        guard let c = app.connection, c.libraryName != nil else { return "server.rack" }
        return c.revoked ? "exclamationmark.icloud" : "checkmark.icloud"
    }

    private func statusText(_ c: PhoneConnection) -> String {
        if c.revoked { return "Removed from \(c.libraryName ?? "the library") · reading on this iPhone only" }
        let wait = c.waiting > 0 ? " · \(c.waiting) waiting" : ""
        return "\(c.libraryName ?? "") · \(c.status)\(wait)"
    }

    /// Books in the library server with no copy here yet. Downloading verifies the bytes before admitting them.
    private var serverSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: "In your library").padding(.top, 28).padding(.bottom, 14)
            ForEach(app.remoteOnly) { book in
                Rectangle().fill(Ink.ink).frame(height: Ink.hair)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.title).font(Ink.serif(20, relativeTo: .title3)).fixedSize(horizontal: false, vertical: true)
                        if !book.authors.isEmpty { Text(book.authors).foregroundStyle(Ink.muted) }
                        Text(ByteCountFormatter.string(fromByteCount: Int64(book.size), countStyle: .file))
                            .font(Ink.mono(12)).foregroundStyle(Ink.muted)
                    }
                    Spacer()
                    if downloading.contains(book.id) {
                        ProgressView().tint(Ink.muted).frame(width: 52, height: 44)
                            .accessibilityLabel("Downloading \(book.title)")
                    } else {
                        Button { download(book) } label: {
                            Image(systemName: "icloud.and.arrow.down").font(.title3).frame(width: 52, height: 44)
                                .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
                        }
                        .accessibilityLabel("Download \(book.title)")
                        .accessibilityIdentifier("server-book-\(book.id)")
                    }
                }
                .padding(.vertical, 14)
            }
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
        }
    }

    private func download(_ book: ServerBook) {
        downloading.insert(book.id)
        Task {
            _ = await app.download(book)
            downloading.remove(book.id)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "No books yet")
            Text("Add EPUB files from Files. Sanguine keeps a copy on this phone and reads it offline.")
                .foregroundStyle(Ink.muted)
            Button("Add books from Files") { picking = true }
                .buttonStyle(PrimaryButtonStyle())
            if app.connection?.libraryName == nil {
                Button("Pair with your library server") { pairing = true }
                    .buttonStyle(OutlineButtonStyle())
                    .accessibilityIdentifier("pair-from-empty")
            }
            Spacer()
        }
        .padding(Ink.margin)
        .padding(.top, 12)
    }

    private func continueSection(_ book: BookRecord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionLabel(text: "Continue").padding(.top, 24)
            HStack(alignment: .top, spacing: 16) {
                Jacket(title: book.title, author: book.author)
                    .frame(width: 96, height: 140)
                VStack(alignment: .leading, spacing: 8) {
                    Text(book.title).font(Ink.serif(24, relativeTo: .title2)).lineLimit(3)
                    if !book.author.isEmpty { Text(book.author).foregroundStyle(Ink.muted) }
                    if let opened = book.opened {
                        Text("On this phone · \(opened.formatted(.relative(presentation: .named)))")
                            .font(Ink.mono(12)).foregroundStyle(Ink.muted)
                    }
                    ProgressLine(fraction: book.percentage ?? 0)
                        .padding(.top, 4)
                }
            }
            .accessibilityElement(children: .combine)
            Button("Continue reading") { app.openDigest = book.digest }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("continue")
        }
    }

    private var listSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: app.continueBook == nil ? "On this phone" : "Also on this phone")
                .padding(.top, 28).padding(.bottom, 14)
            ForEach(app.otherBooks) { book in
                Rectangle().fill(Ink.ink).frame(height: Ink.hair)
                Button { app.openDigest = book.digest } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title).font(Ink.serif(20, relativeTo: .title3)).multilineTextAlignment(.leading)
                            if !book.author.isEmpty { Text(book.author).foregroundStyle(Ink.muted) }
                        }
                        Spacer()
                        Text(book.percentage.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "New")
                            .font(Ink.mono(12)).foregroundStyle(Ink.muted)
                    }
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the book")
            }
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
        }
    }
}

/// An outlined progress line with a red fill. Decorative: the row it sits in reads the details.
struct ProgressLine: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(Ink.red).frame(width: geo.size.width * min(max(fraction, 0), 1))
        }
        .frame(height: 10)
        .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int((fraction * 100).rounded(.down))) percent")
    }
}

/// A typographic stand-in for a cover: the title set in red within a square frame.
struct Jacket: View {
    let title: String
    let author: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer()
            Rectangle().fill(Ink.red).frame(height: 3)
            Text(title).font(Ink.serif(15)).foregroundStyle(Ink.red).lineLimit(4).minimumScaleFactor(0.7)
            Text(author.uppercased()).font(Ink.mono(8)).tracking(1).foregroundStyle(Ink.red).lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Ink.paper)
        .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
        .accessibilityHidden(true)
    }
}

/// "Added 1 of 4 files": one row per picked file and one Done.
struct ImportSummary: View {
    @Bindable var app: AppModel

    var body: some View {
        let results = app.importResults ?? []
        let added = results.filter { $0.outcome == .added }.count
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Added \(added) of \(results.count) \(results.count == 1 ? "file" : "files")")
                        .font(Ink.serif(26, relativeTo: .title)).foregroundStyle(Ink.red)
                        .accessibilityAddTraits(.isHeader)
                    Text("From Files · each file is reported once").font(Ink.mono(12)).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button { app.importResults = nil } label: {
                    Image(systemName: "xmark").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close")
            }
            .padding(Ink.margin)
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(results) { row($0) }
                }
                .padding(.horizontal, Ink.margin)
            }
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
            Button("Done") { app.importResults = nil }
                .buttonStyle(PrimaryButtonStyle())
                .padding(Ink.margin)
        }
        .foregroundStyle(Ink.ink)
        .background(Ink.paper.ignoresSafeArea())
    }

    private func row(_ r: ImportResult) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.filename).font(Ink.mono(15, .bold)).lineLimit(2)
                    Text(message(r)).foregroundStyle(Ink.muted)
                }
                Spacer()
                trailing(r)
            }
            .padding(.vertical, 14)
            Rectangle().fill(Ink.ink).frame(height: Ink.hair)
        }
    }

    private func message(_ r: ImportResult) -> String {
        let title = r.digest.flatMap(app.record)?.title ?? "The book"
        switch r.outcome {
        case .added: return "\(title) is in your library."
        case .alreadyHere: return "The same book is already here. Nothing was copied."
        case .notEPUB: return "Sanguine reads EPUB files only."
        case .damaged: return "The file could not be read. Try exporting it again."
        case .tooLarge: return "The file is larger than 1 GiB."
        }
    }

    @ViewBuilder
    private func trailing(_ r: ImportResult) -> some View {
        switch r.outcome {
        case .added:
            Badge(text: "Added")
        case .alreadyHere:
            Button("Open") {
                app.importResults = nil
                app.openDigest = r.digest
            }
            .buttonStyle(OutlineButtonStyle())
        case .notEPUB:
            Badge(text: "Not an EPUB")
        case .damaged:
            Badge(text: "Damaged")
        case .tooLarge:
            Badge(text: "Too large")
        }
    }
}

private struct Badge: View {
    let text: String
    var body: some View {
        Text(text).font(Ink.mono(13, .bold))
            .padding(.horizontal, 8).padding(.vertical, 6)
            .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
    }
}

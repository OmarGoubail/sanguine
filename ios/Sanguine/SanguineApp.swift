import SwiftUI

@main
struct SanguineApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup { RootView(app: app) }
    }
}

/// The library, or the open book. The open book is remembered, so a relaunch returns to the same page.
struct RootView: View {
    @Bindable var app: AppModel
    @SceneStorage("openBook") private var restored = ""
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let digest = app.openDigest, let book = app.record(digest), let session = app.session(for: book),
               let searcher = app.searchSession(for: book) {
                ReaderView(model: ReaderModel(digest: digest, title: book.title, saved: book.progress, session: session) { progress, pct in
                    app.saveProgress(digest, progress: progress, percentage: pct)
                }, appearance: app.appearance, connection: app.connection,
                   search: SearchModel(session: searcher), highlights: app.highlights, refresh: app.syncRevision,
                   keepPlace: { if let rec = app.record(digest) { app.connection?.queueProgress(rec) } }, close: { app.openDigest = nil })
                .id(digest)
            } else {
                LibraryView(app: app)
            }
        }
        .tint(Ink.red)
        .onAppear {
            if app.openDigest == nil, !restored.isEmpty, app.record(restored) != nil { app.openDigest = restored }
        }
        .onChange(of: phase) { _, now in
            if now == .active, let connection = app.connection { Task { await connection.sync() } }
        }
        .onChange(of: app.openDigest) { _, digest in
            restored = digest ?? ""
            // The connection never moves the open book's page; it only offers a newer position for it.
            app.connection?.openDigest = digest
            if let digest { app.markOpened(digest) }
        }
    }
}

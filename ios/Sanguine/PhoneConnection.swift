import Foundation
import Observation
import Security

/// The library folder holds only a random Keychain account name. Container paths change across app updates.
struct PhoneCredential {
    let root: URL
    private var accountFile: URL { root.appendingPathComponent("phone-account") }
    private var service: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "dev.sanguine.reader.pairing",
         kSecAttrSynchronizable as String: false]
    }

    private func query() throws -> [String: Any] {
        let account = try String(contentsOf: accountFile, encoding: .utf8)
        guard UUID(uuidString: account) != nil else { throw AccessError.unauthorized }
        var request = service
        request[kSecAttrAccount as String] = account
        return request
    }

    func load() throws -> PairedDevice? {
        var request: [String: Any]
        do { request = try query() }
        catch CocoaError.fileReadNoSuchFile {
            // Keychain survives uninstall. Only a missing account in the app's own library means a fresh install.
            if root == LibraryStore.defaultRoot() { try delete(service) }
            return nil
        }
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AccessError.unauthorized }
        return try JSONDecoder.access.decode(PairedDevice.self, from: data)
    }

    func save(_ approved: PairedDevice) throws {
        try PairedDevice.recordPaired(root: root)
        if !FileManager.default.fileExists(atPath: accountFile.path) {
            try UUID().uuidString.write(to: accountFile, atomically: true, encoding: .utf8)
        }
        let key = try query()
        let fields: [String: Any] = [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                     kSecValueData as String: try JSONEncoder.access.encode(approved)]
        var status = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(key.merging(fields) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AccessError.filePermissions("Keychain") }
    }

    func forget() throws { try delete(query()) }

    private func delete(_ key: [String: Any]) throws {
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccessError.unauthorized }
    }
}

/// One paired library. The app and this connection share the main actor's local stores.
@MainActor @Observable
final class PhoneConnection {
    private let store: LibraryStore
    let highlights: HighlightStore
    var onChange: (() -> Void)?
    var openDigest: String? { didSet { if openDigest != oldValue { offeredPosition = nil } } }
    private(set) var offeredPosition: ProgressHead?
    private(set) var books: [ServerBook] = []
    private(set) var libraryName: String?
    private(set) var code: String?
    private(set) var pin: String?
    private(set) var busy = false
    private(set) var status = "Not connected"
    private(set) var revoked = false
    private(set) var mismatch = false
    private(set) var waiting = 0
    private(set) var positionConflicts: [ServerBook] = []
    private(set) var highlightConflicts: [String] = []

    @ObservationIgnored private var device: PairedDevice?
    @ObservationIgnored private var client: SyncClient?
    @ObservationIgnored private var pairing: Task<PairedDevice, Error>?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    private var revokedFile: URL { store.root.appendingPathComponent("revoked-device") }
    private var held = 0

    init(store: LibraryStore) {
        self.store = store
        highlights = HighlightStore(libraryRoot: store.root)
        do {
            if let saved = try PhoneCredential(root: store.root).load() { try connect(saved) }
        } catch { status = "Cannot read this pairing. Pair again." }
    }

    private func connect(_ saved: PairedDevice) throws {
        guard let origin = saved.origins.first, LibraryOrigin.parse(origin.absoluteString) == origin,
              !saved.deviceID.isEmpty else { throw AccessError.badAddress }
        device = saved
        libraryName = saved.libraryName
        // Keep the prior client for offline edits, but never reconnect it after a confirmed revocation.
        revoked = (try? String(contentsOf: revokedFile, encoding: .utf8)) == saved.deviceID
        guard saved.scopes.contains("sync") else {
            client = nil
            status = "Sync access is required. Disconnect and ask the owner to grant sync."
            return
        }
        let client = SyncClient(config: try .paired(saved), root: store.root)
        self.client = client
        held = OutboxTransfer.pending(root: store.root, except: client.statePath)
        status = revoked ? "Access removed. Pair again." : "Paired"
        publish(client)
    }

    func pair(address: String, setupCode: String = "", trustedPin: String = "") async {
        guard !busy, device == nil || revoked else { return }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin: URL
        let key: LibraryPin?
        if text.lowercased().hasPrefix("sanguine:") {
            guard trustedPin.isEmpty, setupCode.isEmpty, let link = LibraryOrigin.link(text), link.origin.scheme == "https" else {
                status = "Check the library link. Paste it without a separate code or fingerprint."
                return
            }
            origin = link.origin
            key = link.pin
        } else if let url = LibraryOrigin.parse(text) {
            origin = url
            key = trustedPin.isEmpty ? nil : LibraryPin(trustedPin)
            guard trustedPin.isEmpty || (key != nil && origin.scheme == "https") else {
                status = "Check the library fingerprint and HTTPS address."
                return
            }
        } else {
            status = "Enter a library HTTPS address. HTTP works only on loopback."
            return
        }
        guard setupCode.isEmpty || LibraryOrigin.isLoopback(origin.host ?? "") else {
            status = "Set up the owner on the server first."
            return
        }
        busy = true
        pin = key?.grouped
        status = "Requesting a code…"
        let task = Task { () throws -> PairedDevice in
            let access = AccessClient(origin: origin, token: nil,
                                      transport: PinnedTransport(pin: key, allowSelfSigned: false), linkPin: key)
            var start = try await access.requestCode(name: "iPhone", model: "iPhone")
            try Task.checkCancellation()
            code = UserCode.display(start.userCode)
            if !setupCode.isEmpty { try await access.setup(code: setupCode, for: start) }
            status = setupCode.isEmpty ? "Waiting for owner approval…" : "Finishing setup…"
            while start.expires > Date() {
                try await Task.sleep(for: .seconds(min(start.interval, 600)))
                switch try await access.poll(start) {
                case .paired(let approved):
                    guard !approved.deviceID.isEmpty else { throw AccessError.badAddress }
                    return approved
                case .pending: break
                case .slowDown: start.interval = min(start.interval, 600) + 5
                case .denied: throw AccessError.unauthorized
                case .expired: throw AccessError.ended
                }
            }
            throw AccessError.ended
        }
        pairing = task
        do {
            defer {
                code = nil
                pin = nil
                pairing = nil
                busy = false
            }
            let approved = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            do {
                guard !task.isCancelled, !Task.isCancelled else { throw CancellationError() }
                try PhoneCredential(root: store.root).save(approved)
            } catch {
                // Revoke only the new grant, even if the caller cancelled while the server issued it.
                let cleanup = Task { try await revoke(approved) }
                switch await cleanup.result {
                case .success:
                    status = error is CancellationError ? "Pairing cancelled" : "Could not save this pairing in Keychain. New access revoked. Try again."
                case .failure(AccessError.lastOwner):
                    status = "Pairing not saved. Set up another owner on the server, then remove this iPhone from Devices."
                case .failure:
                    status = "Pairing not saved. Ask the owner to remove the newly approved iPhone from Devices before retrying."
                }
                return
            }
            try connect(approved)
        } catch where task.isCancelled || Task.isCancelled { status = "Pairing cancelled" }
        catch AccessError.unauthorized { status = "Pairing denied" }
        catch AccessError.pinChanged, AccessError.keyMismatch, AccessError.originMismatch {
            status = "Library identity mismatch. Check the library link."
        } catch AccessError.badSetupCode { status = "Check the setup code on the server." }
        catch AccessError.ended { status = "Code expired. Pair again." }
        catch { status = "Pairing failed. Check the server and try again." }
        if !revoked, client != nil { await sync() }
    }

    func cancelPairing() { pairing?.cancel() }

    private func revoke(_ grant: PairedDevice) async throws {
        let transport = PinnedTransport(pin: grant.pin, allowSelfSigned: false)
        try await AccessClient(device: grant, transport: transport).revokeSelf()
    }

    func disconnect() async {
        guard !busy, let device else { return }
        busy = true
        defer { busy = false }
        do {
            if !revoked { try await revoke(device) }
            try PhoneCredential(root: store.root).forget()
            self.device = nil
            client = nil
            libraryName = nil
            books = []
            offeredPosition = nil
            positionConflicts = []
            highlightConflicts = []
            revoked = false
            mismatch = false
            status = "Not connected"
        } catch AccessError.lastOwner { status = "Add another owner before disconnecting." }
        catch { status = "Could not revoke access. Reconnect and try again." }
    }

    func download(_ book: ServerBook) async -> BookRecord? {
        guard !busy, !revoked, !mismatch, let client, books.contains(book) else { return nil }
        busy = true
        defer { busy = false }
        status = "Downloading…"
        do {
            _ = try await client.libraryGeneration()
            let file = try await client.download(book, into: store.root)
            defer { try? FileManager.default.removeItem(at: file) }
            try Task.checkCancellation()
            try store.admit(file, expected: book.digest, title: book.title, author: book.authors)
            try reconcile(client)
            status = "Downloaded"
            return store.record(book.digest)
        } catch {
            failed(error, client)
            return nil
        }
    }

    func queueProgress(_ record: BookRecord) {
        guard let progress = record.progress, Position.parse(progress) != nil else { return }
        if openDigest == record.digest { offeredPosition = nil }
        edit(record.digest) { client, book in
            try client.choose(book, progress: progress, percentage: record.percentage ?? 0)
        }
    }

    func queueHighlight(_ digest: String, highlight: Highlight) {
        guard highlight.isValid else { return }
        edit(digest) { client, book in
            try client.queueAnnotation(id: highlight.id, edition: book.edition, action: "upsert", patch: highlight.patch)
        }
    }

    func queueDeletion(_ digest: String, id: String) {
        edit(digest) { client, book in
            try client.queueAnnotation(id: id, edition: book.edition, action: "delete", patch: nil)
        }
    }

    func resolvePosition(_ book: ServerBook, keepMine: Bool) {
        guard positionConflicts.contains(book) else { return }
        edit(book.digest) { client, current in
            try client.resolve(current, keepMine: keepMine)
            try reconcile(client)
        }
    }

    func resolveHighlight(_ id: String, keepMine: Bool) {
        guard let edition = client?.snapshot().annConflicts[id]?.edition,
              let book = books.first(where: { $0.edition == edition }) else { return }
        edit(book.digest) { client, _ in
            try client.resolveAnnotation(id: id, keepMine: keepMine)
            try reconcile(client)
        }
    }

    private func edit(_ digest: String, _ change: (SyncClient, ServerBook) throws -> Void) {
        guard let client, let record = store.record(digest), let book = client.bookForLocalEdit(record) else { return }
        do { try change(client, book) }
        catch { status = "Could not save changes for sync. Retry before quitting." }
        // Turning a page should not sort the catalog or redraw the library.
        updateWaiting(client.snapshot())
        if !revoked { scheduleSync() }
    }

    private func scheduleSync() {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.scheduled = nil
            await self?.sync()
        }
    }

    func sync() async {
        guard let client, !revoked else { return }
        if busy { scheduleSync(); return }
        scheduled?.cancel()
        scheduled = nil
        busy = true
        defer { busy = false }
        status = "Syncing…"
        do {
            // Transfer before learning heads. A previous device's waiting edit must not replace a newer head.
            held = try await OutboxTransfer.run(root: store.root, into: client).held
            try await client.refreshCatalog()
            try await client.pull()
            try reconcile(client)
            try await client.push()
            try reconcile(client)
            if !positionConflicts.isEmpty || !highlightConflicts.isEmpty { status = "Changes need review" }
            else { status = waiting == 0 ? "Synced" : "Changes waiting" }
        } catch { failed(error, client) }
    }

    private func publish(_ client: SyncClient) {
        let s = client.snapshot()
        mismatch = client.libraryMismatch
        books = revoked ? [] : s.books.values.filter { !$0.trashed }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        positionConflicts = books.filter { s.conflicts[$0.progressID] != nil }
        highlightConflicts = revoked ? [] : s.annConflicts.keys.sorted()
        if mismatch { status = "Different library. Sync stopped." }
        updateWaiting(s)
    }

    private func updateWaiting(_ s: SyncState) {
        if !mismatch { waiting = held + s.queued.count + s.inflight.count + s.annQueued.count + s.annInflight.count }
    }

    private func failed(_ error: Error, _ client: SyncClient) {
        switch error {
        case SyncError.http(401, _), SyncError.collectionsUnavailable(401):
            revoked = true
            status = "Access removed. Pair again."
            do { try device?.deviceID.write(to: revokedFile, atomically: true, encoding: .utf8) }
            catch { status = "Access removed. Could not save the signed-out state." }
        case SyncError.unidentifiedLibrary: status = "Cannot verify this library. Sync stopped."
        case SyncError.offline: status = "Offline. Changes stay on this iPhone."
        case is LibraryError: status = "Download failed verification."
        default: status = "Could not sync. Try again."
        }
        offeredPosition = nil
        publish(client)
    }

    /// Apply only to matching local copies. A download can arrive after its progress and highlights.
    private func reconcile(_ client: SyncClient) throws {
        let s = client.snapshot()
        let copies = Dictionary(s.books.values.filter { !$0.trashed }.map { ($0.digest, $0) }, uniquingKeysWith: { a, _ in a })
        let annotations = Dictionary(grouping: s.annotations, by: { $0.value.edition })
        offeredPosition = nil
        for var record in store.books {
            guard let book = copies[record.digest] else { continue }
            let pid = book.progressID
            if record.serverID == nil {
                if s.queued[pid] == nil, let progress = record.progress, Position.parse(progress) != nil {
                    try client.link(book, localProgress: progress, percentage: record.percentage)
                }
                for mark in highlights.all(book.digest) where mark.isValid && s.annBase[mark.id] == nil && !client.annotationBusy(mark.id) {
                    try client.queueAnnotation(id: mark.id, edition: book.edition, action: "upsert", patch: mark.patch)
                }
                record.serverID = book.id
                store.update(record)
            }
            let state = client.snapshot()
            if let head = state.heads[pid], state.conflicts[pid] == nil, state.inflight[pid] == nil, state.queued[pid] == nil,
               head.progress != record.progress, head.progress.map({ Position.parse($0) != nil }) ?? true {
                if openDigest == book.digest { offeredPosition = head }
                else {
                    record.progress = head.progress
                    record.percentage = head.percentage
                    store.update(record)
                }
            }
            for (id, head) in annotations[book.edition] ?? [] where !client.annotationBusy(id) {
                let old = highlights.get(book.digest, id)
                if head.deleted {
                    if old != nil { try highlights.remove(book.digest, id) }
                } else if var mark = Highlight.fromServer(id: id, data: head.object), old?.sameContent(mark) != true {
                    if let old { mark.created = old.created }
                    try highlights.put(book.digest, mark)
                }
            }
        }
        if !s.annChanged.isEmpty { _ = try client.drainAnnotationChanges() }
        publish(client)
        onChange?()
    }
}

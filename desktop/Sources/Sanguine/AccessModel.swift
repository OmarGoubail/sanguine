import AppKit
import SanguineCore

/// Devices and agent grants for this Mac. Owns no reading state, so it never moves a position.
/// Owner calls use this Mac's owner pairing, else the legacy token from server.json on a Mac that never paired.
@MainActor
final class AccessModel: ObservableObject {
    enum Tab: String { case devices, agents }

    enum Screen: Equatable {
        case home
        case pairing
        case review(WaitingPairing)
        case allowed(name: String, scopes: [String])
        case denied
        case device(String)
        case connect
        case code(ConnectCode, name: String)
    }

    enum PairState: Equatable { case asking, showing, denied, expired, failed(String) }

    enum Confirm: Equatable { case removeDevice(String), revokeGrant(String), disconnectMac }

    @Published var tab: Tab = .devices
    @Published var screen: Screen = .home { didSet { if screen != oldValue { flash = nil } } }
    @Published var confirm: Confirm?
    @Published var error: String?
    @Published var busy = false

    @Published private(set) var paired: PairedDevice?
    @Published private(set) var devices: [DeviceInfo] = []
    @Published private(set) var agents: [AgentGrant] = []
    @Published private(set) var loaded = false

    // This Mac asks.
    @Published var address = ""
    @Published var macName = AccessModel.defaultName
    @Published private(set) var pairing: PairingStart?
    @Published private(set) var pairState: PairState = .asking
    private var pairTask: Task<Void, Never>?

    // This Mac becomes the first owner with the server's setup code.
    @Published var setupMode = false
    @Published var setupCode = ""
    @Published var keysMatch = false
    /// The waiting request the setup code approves. Its pin is what the person compares with the server terminal.
    @Published private(set) var setupStart: PairingStart?
    @Published private(set) var settingUp = false

    // The owner approves.
    @Published var codeEntry = ""
    @Published private(set) var codeTries = 0
    @Published var reviewName = ""
    @Published var allowSync = true
    @Published var allowImport = false
    @Published var held = false
    @Published var renameText = ""
    @Published var discardDrafts = false

    // The owner grants.
    @Published var agentName = "Jacket helper"
    @Published var agentOps: Set<AgentOperation> = [.booksDetails, .jacketsDraft]
    @Published var agentBooks: Set<String> = []
    @Published var agentLength: GrantLength = .day

    let root: URL
    let legacy: ServerConfig?
    /// Library books by digest, from the app's catalog. Agents get a fixed list of these.
    let books: () -> [ServerBook]
    private let transport: ((LibraryPin?) -> AccessTransport)?

    init(root: URL, legacy: ServerConfig?, books: @escaping () -> [ServerBook], transport: ((LibraryPin?) -> AccessTransport)? = nil) {
        self.root = root
        self.legacy = legacy
        self.books = books
        self.transport = transport
        do { paired = try PairedDevice.load(root: root) } catch { self.error = "\(error)" }
        address = legacy?.url.host.map { h in legacy!.url.port.map { "\(h):\($0)" } ?? h } ?? ""
        if let legacy, legacy.url.scheme == "http" { address = legacy.url.absoluteString }
        if let p = paired { address = p.origins[0].absoluteString }
    }

    static var defaultName: String { Host.current().localizedName ?? "This Mac" }

    static var model: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        let m = String(cString: buf)
        return m.isEmpty ? "Mac" : m
    }

    private func pipe(_ pin: LibraryPin?) -> AccessTransport { transport?(pin) ?? PinnedTransport(pin: pin) }

    /// The address field: a library link (origin and pin from the operator) or a typed address.
    private func target() -> (origin: URL, pin: LibraryPin?)? {
        if let l = LibraryOrigin.link(address) { return (l.origin, l.pin) }
        return LibraryOrigin.parse(address).map { ($0, nil) }
    }

    private func discover(_ origin: URL, linkPin: LibraryPin?, name: String) async throws -> PairingStart {
        // A link names the key: trust only it, from the first request. No discovery.
        if let linkPin {
            return try await AccessClient(origin: origin, token: nil, transport: pipe(linkPin), linkPin: linkPin).requestCode(name: name, model: Self.model)
        }
        let host = origin.host ?? ""
        let local = LibraryOrigin.allowsFirstUseKey(host)
        let discovery = transport?(nil) ?? PinnedTransport(pin: nil, allowSelfSigned: local)
        return try await AccessClient(origin: origin, token: nil, transport: discovery).requestCode(name: name, model: Self.model)
    }

    /// Who approves on this Mac: an owner pairing, else the legacy token during migration.
    var owner: AccessClient? { AccessClient.owner(paired: paired, legacy: legacy, root: root, transport: transport) }

    var usesLegacy: Bool { !(paired?.isOwner ?? false) && legacy != nil && AccessClient.legacyAllowed(root: root) }

    var liveBooks: [ServerBook] { books().filter { !$0.trashed }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending } }

    func open(_ t: Tab) {
        tab = t
        screen = .home
        error = nil
        flash = nil
        Task { await refresh() }
    }

    func refresh() async {
        guard let owner else { loaded = true; return }
        do {
            async let d = owner.devices()
            async let a = owner.agents()
            devices = try await d
            // Live grants first, then ended and revoked ones.
            let rank: [AgentGrant.State: Int] = [.connected: 0, .waiting: 1, .ended: 2, .revoked: 3]
            agents = try await a.enumerated().sorted { (rank[$0.element.state()]!, $0.offset) < (rank[$1.element.state()]!, $1.offset) }.map(\.element)
            error = nil
        } catch { self.error = "\(error)" }
        loaded = true
    }

    private func run(_ f: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            do { try await f() } catch { self.error = "\(error)" }
            busy = false
        }
    }

    // MARK: This Mac asks

    func startPairing() {
        flash = nil
        guard let (origin, linkPin) = target() else {
            error = address.lowercased().hasPrefix("http://") ? AccessError.insecure.description : AccessError.badAddress.description
            return
        }
        let name = macName.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultName : macName.trimmingCharacters(in: .whitespaces)
        pairTask?.cancel()
        error = nil
        pairState = .asking
        screen = .pairing
        pairTask = Task { [weak self] in
            do {
                guard let self else { return }
                let start = try await self.discover(origin, linkPin: linkPin, name: name)
                guard !Task.isCancelled else { return }
                let client = AccessClient(origin: origin, token: nil, transport: self.pipe(start.pin))
                self.pairing = start
                self.pairState = .showing
                await self.poll(client, start)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.pairState = .failed("\(error)")
            }
        }
    }

    /// RFC 8628 polling: every interval, 5 more seconds on slow_down, back off to 60 seconds after network errors.
    private func poll(_ client: AccessClient, _ start: PairingStart) async {
        var interval = start.interval, backoff = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(interval + backoff) * 1_000_000_000)
            if Task.isCancelled { return }
            if start.expires <= Date() { pairState = .expired; return }
            do {
                switch try await client.poll(start) {
                case .pending: backoff = 0
                case .slowDown: interval += 5
                case .denied: pairState = .denied; return
                case .expired: pairState = .expired; return
                case .paired(let device):
                    try device.save(root: root)
                    paired = device
                    pairing = nil
                    settingUp = false
                    setupStart = nil
                    setupMode = false
                    credentialChanged()
                    screen = .home
                    flash = "Connected to \(device.libraryName) as \(device.name)."
                    await refresh()
                    return
                }
            } catch AccessError.unreachable {
                backoff = min(max(5, backoff * 2), 60)
            } catch {
                pairState = .failed("\(error)")
                return
            }
        }
    }

    @Published var flash: String?
    /// Called after this Mac's pairing changes, so the app rebuilds its sync client.
    var credentialChanged: () -> Void = {}

    /// Typed setup: ask for a request, show the key to compare, then spend the setup code on it.
    func becomeOwner() {
        flash = nil
        guard let (origin, linkPin) = target() else {
            error = address.lowercased().hasPrefix("http://") ? AccessError.insecure.description : AccessError.badAddress.description
            return
        }
        guard UserCode.normalize(setupCode) != nil else { error = "The setup code has 8 letters, like KCVB-TQZM."; return }
        let name = macName.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultName : macName.trimmingCharacters(in: .whitespaces)
        run {
            let start: PairingStart
            if let s = self.setupStart, s.origin == origin, s.expires > Date().addingTimeInterval(30) { start = s }
            else { start = try await self.discover(origin, linkPin: linkPin, name: name); self.setupStart = start; self.keysMatch = false }
            // A self-signed key must be compared with the server terminal before the code leaves this Mac,
            // unless the operator's link named it and the library answered with it.
            if start.pin != nil && !start.pinFromLink && !self.keysMatch {
                self.error = "Compare the library key below with the server terminal. Confirm only if they match."
                return
            }
            let client = AccessClient(origin: origin, token: nil, transport: self.pipe(start.pin))
            try await client.setup(code: self.setupCode, for: start)
            self.setupCode = ""
            self.settingUp = true
            self.pairing = start
            self.pairState = .showing
            self.screen = .pairing
            self.pairTask = Task { [weak self] in await self?.poll(client, start) }
        }
    }

    func cancelPairing() {
        // RFC 8628 has no cancel call. The request expires on the server.
        pairTask?.cancel()
        pairTask = nil
        pairing = nil
        settingUp = false
        pairState = .asking
        screen = .home
    }

    func disconnectMac() {
        guard let p = paired else { return }
        confirm = nil
        run {
            do { try await AccessClient(device: p, transport: self.pipe(p.pin)).revokeSelf() }
            catch AccessError.unauthorized {}  // Already removed by an owner.
            // If the paired-before record cannot be saved, the pairing stays and the error shows. Nothing falls back.
            try PairedDevice.forget(root: self.root)
            self.paired = nil
            self.credentialChanged()
            self.flash = "This Mac is no longer connected. Books on it stay. It syncs again only after you pair it."
            await self.refresh()
        }
    }

    // MARK: The owner approves

    func review() {
        guard let owner else { return }
        if codeTries >= 5 { error = AccessError.tooMany.description; return }
        flash = nil
        guard let code = UserCode.normalize(codeEntry) else { error = "Codes have 8 letters, like WDJB-MJHT."; return }
        run {
            do {
                let p = try await owner.lookup(code: code)
                self.reviewName = p.name
                self.allowSync = true
                self.allowImport = false
                self.held = false
                self.codeEntry = ""
                self.screen = .review(p)
            } catch AccessError.notFound {
                self.codeTries += 1
                self.error = "No device is waiting with \(UserCode.display(code)). \(max(0, 5 - self.codeTries)) tries left."
            }
        }
    }

    func allow(_ p: WaitingPairing) {
        guard let owner else { return }
        if p.fromInternet && !held { error = AccessError.heldRequired.description; return }
        let name = reviewName.trimmingCharacters(in: .whitespaces).isEmpty ? p.name : reviewName.trimmingCharacters(in: .whitespaces)
        let scopes: [DeviceScope] = [.books] + (allowSync ? [.sync] : []) + (allowImport ? [.import] : [])
        run {
            try await owner.approve(p, name: name, scopes: scopes, held: self.held)
            self.screen = .allowed(name: name, scopes: scopes.map(\.rawValue))
            await self.refresh()
        }
    }

    func deny(_ p: WaitingPairing) {
        guard let owner else { return }
        run {
            try await owner.deny(p)
            self.screen = .denied
        }
    }

    func rename(_ id: String) {
        guard let owner else { return }
        let n = renameText.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { error = "Give it a name."; return }
        run {
            try await owner.rename(id, to: n)
            await self.refresh()
            self.flash = "Renamed to \(n)."
        }
    }

    func remove(_ id: String) {
        guard let owner else { return }
        confirm = nil
        let name = devices.first { $0.id == id }?.name ?? "The device"
        run {
            try await owner.remove(id)
            if id == self.paired?.deviceID { try PairedDevice.forget(root: self.root); self.paired = nil; self.credentialChanged() }
            self.screen = .home
            await self.refresh()
            self.flash = "\(name) was removed. It stops at its next request."
        }
    }

    // MARK: The owner grants

    var agentEditions: [String] { liveBooks.map(\.digest).filter { agentBooks.contains($0) } }

    var agentReady: String? {
        if agentName.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name." }
        if agentOps.isEmpty { return "Choose at least one thing it can do." }
        if agentEditions.isEmpty { return "Choose at least one book." }
        return nil
    }

    func startConnect() {
        agentName = "Jacket helper"
        agentOps = [.booksDetails, .jacketsDraft]
        agentBooks = []
        agentLength = .day
        error = nil
        screen = .connect
    }

    func createGrant() {
        guard let owner, agentReady == nil else { return }
        let name = agentName.trimmingCharacters(in: .whitespaces)
        let ops = AgentOperation.allCases.filter { agentOps.contains($0) }
        let eds = agentEditions, len = agentLength
        run {
            let (code, _) = try await owner.createGrant(name: name, operations: ops, editions: eds, length: len)
            self.screen = .code(code, name: name)
            await self.refresh()
        }
    }

    /// Leaves the code screen. The code is gone from this Mac afterwards.
    func doneWithCode() {
        screen = .home
    }

    func revokeGrant(_ id: String) {
        guard let owner else { return }
        confirm = nil
        let discard = discardDrafts
        let grant = agents.first { $0.id == id }
        let name = grant?.name ?? "The agent", waiting = grant?.state() == .waiting
        run {
            try await owner.revokeGrant(id, discardDrafts: discard)
            self.discardDrafts = false
            await self.refresh()
            self.flash = waiting ? "The code for \(name) no longer works. No agent connected." : "\(name) was revoked. Its token stops working now."
        }
    }
}

// MARK: - App shell

extension AppModel {
    /// Opens Devices or Agents over the library. A reader that is open stays open underneath and saves nothing.
    func openAccess(_ tab: AccessModel.Tab) {
        guard let store else { return }
        if access == nil {
            // Owner screens use the legacy token only on a Mac that never paired. See `AccessClient.owner`.
            access = AccessModel(root: store.root, legacy: try? ServerConfig.loadLegacy(root: store.root),
                                 books: { [weak self] in self?.sync.map { Array($0.books.values) } ?? [] })
            access?.credentialChanged = { [weak self] in self?.reconnect() }
        }
        access?.open(tab)
    }

    /// Copies never-sent changes from an older pairing of the same library into this one. See `OutboxTransfer`.
    /// Runs before each sync until it succeeds once for this connection. Until then the older changes show as held.
    /// Returns why it could not run, so sync can tell a removed pairing from a library that is only unreachable.
    @discardableResult
    func transferOutbox() async -> Error? {
        guard let client, client.config.isPaired, let store else { transferChecked = true; return nil }
        do {
            let r = try await OutboxTransfer.run(root: store.root, into: client)
            guard client === self.client else { return nil }
            transferChecked = true
            heldChanges = r.held
            if r.moved > 0 { showToast("\(r.moved) unsent change\(r.moved == 1 ? "" : "s") moved to this pairing.") }
            if r.held > 0 {
                notice = Notice(title: "Changes kept on this Mac",
                                message: "\(r.held) earlier change\(r.held == 1 ? " was" : "s were") not sent. \(r.held == 1 ? "It belongs" : "They belong") to another pairing or library, \(r.held == 1 ? "was" : "were") already sent, or this pairing has a newer change. \(r.held == 1 ? "It stays" : "They stay") on this Mac.")
            }
            return nil
        } catch {
            debug("outbox transfer waits: \(error)")
            guard client === self.client else { return error }
            let waiting = OutboxTransfer.pending(root: store.root, except: client.statePath)
            // A removed pairing gets its own notice from sync; this one is for a library that can be asked later.
            if waiting > 0 && heldChanges != waiting && !AppModel.accessRemoved(error, client) {
                notice = Notice(title: "Earlier changes wait",
                                message: "\(waiting) change\(waiting == 1 ? "" : "s") from an earlier pairing could not be checked yet. \(waiting == 1 ? "It stays" : "They stay") on this Mac and the next sync tries again. \(error)")
            }
            heldChanges = waiting
            return error
        }
    }
}

/// Script commands for screen checks: `access ACTION [ARG]`.
///   devices | agents | close | address TEXT | name TEXT | pair | cancel | code TEXT | review | held | import | allow | deny
///   device N | rename TEXT | remove N | confirm | dismiss | connect | book N | allbooks | op KEY | length SECONDS | create | done
///   revoke N | disconnect | log PATH (state as JSON, with no token or code)
enum AccessScript {
    @MainActor
    static func run(_ a: [String], app: AppModel) {
        guard let cmd = a.first else { return }
        let arg = a.dropFirst().joined(separator: " ")
        if cmd == "devices" || cmd == "agents" { app.openAccess(cmd == "devices" ? .devices : .agents); return }
        guard let m = app.access else { return }
        switch cmd {
        case "close": app.access = nil
        case "address": m.address = arg
        case "name": m.macName = arg
        case "pair": m.startPairing()
        case "setupmode": m.setupMode = true
        case "setupcode": m.setupCode = arg
        case "keysmatch": m.keysMatch = true
        case "owner": m.becomeOwner()
        case "cancel": m.cancelPairing()
        case "code": m.codeEntry = arg
        case "review": m.review()
        case "held": m.held.toggle()
        case "import": m.allowImport.toggle()
        case "allow": if case .review(let p) = m.screen { m.allow(p) }
        case "deny": if case .review(let p) = m.screen { m.deny(p) }
        case "device": if let d = pick(arg, m.devices) { m.renameText = d.name; m.screen = .device(d.id) }
        case "rename": if case .device(let id) = m.screen { m.renameText = arg; m.rename(id) }
        case "remove": if let d = pick(arg, m.devices) { m.confirm = .removeDevice(d.id) }
        case "revoke": if let g = Int(arg).flatMap({ $0 < m.agents.count ? m.agents[$0] : nil }) ?? m.agents.first(where: { $0.name.hasPrefix(arg) && $0.state() != .revoked }) { m.confirm = .revokeGrant(g.id) }
        case "disconnect": m.confirm = .disconnectMac
        case "confirm":
            switch m.confirm {
            case .removeDevice(let id): m.remove(id)
            case .revokeGrant(let id): m.revokeGrant(id)
            case .disconnectMac: m.disconnectMac()
            case nil: break
            }
        case "dismiss": m.confirm = nil
        case "connect": m.startConnect()
        case "book": if let i = Int(arg), i < m.liveBooks.count { m.agentBooks.insert(m.liveBooks[i].digest) }
        case "allbooks": m.agentBooks = Set(m.liveBooks.map(\.digest))
        case "op": if let op = AgentOperation(rawValue: arg) { if m.agentOps.contains(op) { m.agentOps.remove(op) } else { m.agentOps.insert(op) } }
        case "length": if let s = Int(arg), let l = GrantLength(rawValue: s) { m.agentLength = l }
        case "create": m.createGrant()
        case "done": m.doneWithCode()
        case "home": m.screen = .home
        case "log": log(m, to: arg)
        default: break
        }
    }

    /// A device by index or by the start of its name.
    static func pick(_ arg: String, _ ds: [DeviceInfo]) -> DeviceInfo? {
        if let i = Int(arg) { return i < ds.count ? ds[i] : nil }
        return ds.first { $0.name.hasPrefix(arg) }
    }

    @MainActor
    static func log(_ m: AccessModel, to path: String) {
        let screen: String
        switch m.screen {
        case .home: screen = "home"
        case .pairing: screen = "pairing"
        case .review: screen = "review"
        case .allowed: screen = "allowed"
        case .denied: screen = "denied"
        case .device: screen = "device"
        case .connect: screen = "connect"
        case .code: screen = "code"
        }
        let pair: String
        switch m.pairState {
        case .asking: pair = "asking"
        case .showing: pair = "showing"
        case .denied: pair = "denied"
        case .expired: pair = "expired"
        case .failed(let why): pair = "failed: \(why)"
        }
        let o: [String: Any] = [
            "tab": m.tab.rawValue, "screen": screen, "pair": pair, "error": m.error ?? "", "flash": m.flash ?? "",
            "paired": m.paired.map { ["role": $0.role, "name": $0.name, "scopes": $0.scopes, "library": $0.libraryName, "pin": $0.pin?.text ?? ""] } ?? [:],
            "owner": m.owner != nil, "legacy": m.usesLegacy, "qr": m.pairing?.qr ?? "",
            "devices": m.devices.map { "\($0.name) \($0.role) \($0.scopes.joined(separator: ","))" },
            "agents": m.agents.map { "\($0.name) \($0.state().rawValue) \($0.operations.joined(separator: ",")) \($0.editions)" },
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(d); h.write(Data([0x0A])); try? h.close() }
        else { FileManager.default.createFile(atPath: path, contents: d + Data([0x0A])) }
    }
}

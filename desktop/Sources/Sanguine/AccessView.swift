import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import SanguineCore

/// Ink's Devices and Agents screens, after prototypes/studio/devices.html and agents.html.
/// Square corners on every control. Codes show here; tokens never do, only their last four characters.
struct AccessView: View {
    @ObservedObject var model: AccessModel
    let close: () -> Void
    @Environment(\.palette) var pal

    var body: some View {
        VStack(spacing: 0) {
            mast
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let f = model.flash { Note(text: f, tone: .good).padding(.bottom, 6) }
                    if let e = model.error { Note(text: e, tone: .bad).padding(.bottom, 6) }
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(maxWidth: 1180)
                .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 60)
                .frame(maxWidth: .infinity)
            }
        }
        .background(pal.paper)
        .foregroundStyle(pal.ink)
        .overlay { if let c = model.confirm { ConfirmView(model: model, confirm: c) } }
    }

    /// The library's header geometry (`HeaderBand`): same height, title baseline and one rule, so the rule stays put
    /// when Devices replaces the library. The tabs fill the band's height, their labels on the same baseline.
    private var mast: some View {
        HeaderBand {
            HStack(alignment: .lastTextBaseline, spacing: 12) {
                Text("Sanguine").font(Fonts.serif(30, bold: true)).tracking(-1.2).foregroundStyle(pal.accent)
                Text(model.tab == .devices ? "DEVICES" : "AGENTS").font(Fonts.mono(11, bold: true)).tracking(1.2)
            }
            .padding(.leading, 22)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 0) {
                tabButton(.devices, "Devices")
                tabButton(.agents, "Agents")
                Rectangle().fill(pal.ink).frame(width: pal.rule)
                Button(action: close) { bandLabel(Text("↩ Library")).padding(.horizontal, 18).contentShape(Rectangle()) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            .frame(height: HeaderBand<EmptyView>.height - pal.rule)
        }
    }

    /// A label whose baseline sits on the band's title baseline, in a cell as tall as the band.
    private func bandLabel(_ t: Text, bold: Bool = true) -> some View {
        t.font(Fonts.mono(12, bold: bold)).tracking(1).textCase(.uppercase)
            .alignmentGuide(.bottom) { $0[.lastTextBaseline] }
            .frame(height: HeaderBand<EmptyView>.baseline, alignment: .bottom)
            .frame(maxHeight: .infinity, alignment: .top)
    }

    private func tabButton(_ t: AccessModel.Tab, _ label: String) -> some View {
        let on = model.tab == t
        return HStack(spacing: 0) {
            Rectangle().fill(pal.ink).frame(width: pal.rule)
            Button { model.open(t) } label: {
                // Stacked, not overlaid: a bottom overlay would follow the label's baseline guide.
                VStack(spacing: 0) {
                    // The active label is bold at full contrast and the others are muted, so the bar is not the
                    // only sign. Night has no accent color, and a light fill would read as a primary button.
                    bandLabel(Text(label), bold: on).foregroundStyle(on ? pal.ink : pal.muted)
                        .frame(minWidth: 108).padding(.horizontal, 16)
                    Rectangle().fill(on ? pal.accent : .clear).frame(height: 4)
                }
                .fixedSize(horizontal: true, vertical: false)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }

    @ViewBuilder private var content: some View {
        switch model.screen {
        case .home: if model.tab == .devices { DevicesHome(model: model) } else { AgentsHome(model: model) }
        case .pairing: PairingScreen(model: model)
        case .review(let p): ReviewScreen(model: model, p: p)
        case .allowed(let name, let scopes):
            ResultScreen(model: model, title: "Allowed",
                         note: "\(name) can now \(scopes.contains("sync") ? "read and sync" : "read"). It joins the list when it picks up its access, within a few seconds. If it never does, the approval ends with its code.",
                         good: true, scopes: scopes)
        case .denied: ResultScreen(model: model, title: "Denied", note: "You denied the device. It got no access.", good: false, scopes: [])
        case .device(let id): DeviceScreen(model: model, id: id)
        case .connect: ConnectScreen(model: model)
        case .code(let c, let name): CodeScreen(model: model, code: c, name: name)
        }
    }
}

// MARK: - Pieces

struct InkButton: View {
    enum Kind { case solid, outline, danger }
    let title: String
    var kind: Kind = .outline
    var wide = false
    let action: () -> Void
    @Environment(\.palette) var pal
    @Environment(\.isEnabled) var enabled

    var body: some View {
        Button(action: action) {
            Text(title).font(Fonts.ui(14, bold: true))
                .padding(.horizontal, 18).frame(minHeight: 44).frame(maxWidth: wide ? .infinity : nil)
                // Disabled: a muted outline, never a pale fill that reads as a second primary button.
                .foregroundStyle(!enabled ? pal.muted : kind == .solid ? pal.paper : kind == .danger ? pal.accent : pal.ink)
                .background(enabled && kind == .solid ? pal.accent : pal.paper)
                .overlay(Rectangle().strokeBorder(!enabled ? pal.muted : kind == .outline ? pal.ink : pal.accent, lineWidth: !enabled || kind == .outline ? 1 : 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AccessSectionHead: View {
    let title: String
    var detail = ""
    @Environment(\.palette) var pal
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .lastTextBaseline) {
                Text(title).font(Fonts.mono(12, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.accent)
                Spacer()
                Text(detail).font(Fonts.mono(12)).foregroundStyle(pal.muted)
            }
            .frame(minHeight: 40, alignment: .bottom).padding(.bottom, 6)
            Rectangle().fill(pal.ink).frame(height: pal.rule)
        }
        .padding(.top, 20)
    }
}

struct Note: View {
    enum Tone { case good, bad, plain }
    let text: String
    var tone: Tone = .plain
    @Environment(\.palette) var pal
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(tone == .good ? Color(red: 0.12, green: 0.42, blue: 0.2) : tone == .bad ? pal.accent : pal.ink).frame(width: 5)
            Text(text).font(Fonts.ui(14)).padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(pal.soft8)
        .padding(.vertical, 6)
    }
}

struct KV: View {
    let rows: [(String, String)]
    var bad: Set<String> = []
    @Environment(\.palette) var pal
    var body: some View {
        VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(rows[i].0).font(Fonts.mono(11, bold: true)).tracking(1).textCase(.uppercase).foregroundStyle(pal.muted)
                        .frame(width: 130, alignment: .leading)
                    Text(rows[i].1).font(Fonts.ui(14)).foregroundStyle(bad.contains(rows[i].0) ? pal.accent : pal.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .padding(.vertical, 8)
                Rectangle().fill(pal.soft8).frame(height: 1)
            }
        }
    }
}

struct Check: View {
    let title: String
    var detail = ""
    @Binding var on: Bool
    var disabled = false
    @Environment(\.palette) var pal
    var body: some View {
        Button { on.toggle() } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Rectangle().fill(on ? (disabled ? pal.muted : pal.ink) : pal.paper)
                    Rectangle().strokeBorder(disabled ? pal.muted : pal.ink, lineWidth: 2)
                    if on { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(pal.paper) }
                }
                .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Fonts.ui(14, bold: true))
                    if !detail.isEmpty { Text(detail).font(Fonts.ui(13)).foregroundStyle(pal.muted) }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled).foregroundStyle(disabled ? pal.muted : pal.ink)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct Field: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    var mono = false
    var onSubmit: () -> Void = {}
    @Environment(\.palette) var pal
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Fonts.ui(13, bold: true))
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).font(mono ? Fonts.mono(18) : Fonts.ui(15))
                .autocorrectionDisabled()
                .padding(.horizontal, 10).frame(height: 42)
                .background(pal.paper)
                .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: pal.rule))
                .onSubmit(onSubmit)
        }
        .padding(.top, 10)
    }
}

struct Tag: View {
    let text: String
    var solid = false
    var off = false
    @Environment(\.palette) var pal
    var body: some View {
        Text(text).font(Fonts.mono(10, bold: true)).tracking(0.6).textCase(.uppercase)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .foregroundStyle(solid ? pal.paper : off ? pal.muted : pal.ink)
            .background(solid ? pal.accent : .clear)
            .overlay(Rectangle().strokeBorder(solid ? pal.accent : off ? pal.muted : pal.ink, lineWidth: 1))
    }
}

struct Title: View {
    let kicker: String
    let title: String
    var lede = ""
    @Environment(\.palette) var pal
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !kicker.isEmpty { Text(kicker).font(Fonts.mono(11, bold: true)).tracking(1.2).textCase(.uppercase).foregroundStyle(pal.muted) }
            Text(title).font(Fonts.serif(32, bold: true)).tracking(-0.8)
            if !lede.isEmpty { Text(lede).font(Fonts.ui(16)).frame(maxWidth: 620, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.bottom, 8)
    }
}

struct BackLink: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text("‹ \(title)").font(Fonts.ui(14, bold: true)).underline().frame(minHeight: 36) }.buttonStyle(.plain)
    }
}

enum When {
    static func hm(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }
    static func day(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) }
    static func left(_ d: Date, now: Date = Date()) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "ended" }
        let m = Int((s / 60).rounded(.up))
        if m <= 1 { return "under 1 min" }
        if m < 60 { return "\(m) min" }
        let h = Int((Double(m) / 60).rounded())
        return h < 48 ? "\(h) h" : "\(h / 24) days"
    }
    static func ago(_ d: Date?, now: Date = Date()) -> String {
        guard let d else { return "never" }
        let s = now.timeIntervalSince(d)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        return "\(Int(s / 86400)) days ago"
    }
    static func age(_ s: TimeInterval) -> String { ago(Date().addingTimeInterval(-s)) }
}

/// A real QR code (error correction M), drawn with whole pixels per module.
enum QRCode {
    static func image(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: out.extent.width, height: out.extent.height))
    }
}

// MARK: - Devices

struct DevicesHome: View {
    @ObservedObject var model: AccessModel
    @Environment(\.palette) var pal

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                Title(kicker: "Settings › Devices", title: "You approve each device.",
                      lede: "A new reader shows a code. Type it here, check the reader, then allow or deny. Nobody types a password.")
                if model.owner != nil { owner } else { notOwner }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ThisMacCard(model: model).frame(width: 380)
        }
    }

    @ViewBuilder private var notOwner: some View {
        AccessSectionHead(title: "Add a device")
        if model.paired != nil {
            Note(text: "This Mac is a reader. Readers can never approve or remove devices, or manage agents. Use an owner's phone.")
        } else {
            Note(text: "Only an owner approves devices. Pair this Mac first, or approve from an owner's phone.")
        }
    }

    @ViewBuilder private var owner: some View {
        AccessSectionHead(title: "Add a device", detail: "Code on the device")
        HStack(alignment: .bottom, spacing: 10) {
            Field(label: "Code", text: $model.codeEntry, placeholder: "XXXX-XXXX", mono: true) { model.review() }.frame(maxWidth: 260)
            InkButton(title: "Review", kind: .solid) { model.review() }.disabled(model.busy || model.codeEntry.isEmpty)
        }
        Text("8 letters. Dashes and capitals don't matter. Codes last 10 minutes.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 6)

        let live = model.devices
        AccessSectionHead(title: "On this library", detail: model.loaded ? "\(live.count)" : "…")
        ForEach(live) { d in
            Button { model.renameText = d.name; model.screen = .device(d.id) } label: { DeviceRow(d: d, thisMac: d.id == model.paired?.deviceID) }
                .buttonStyle(.plain)
        }
        if model.loaded && live.isEmpty && model.error == nil {
            Text("No paired devices yet.").font(Fonts.ui(14)).foregroundStyle(pal.muted).padding(.vertical, 12)
        }
        if model.usesLegacy {
            Row(title: "Legacy app token", detail: "SANGUINE_TOKEN gives full access. This Mac uses it now. Pair each app, then remove it from the server.") { Tag(text: "Legacy") }
        }
        AccessSectionHead(title: "Agents")
        Button { model.open(.agents) } label: {
            Row(title: "Agent access", detail: "Agents get limited, expiring grants. Manage them on their own screen.") { Text("›").font(Fonts.mono(18)).foregroundStyle(pal.muted) }
        }
        .buttonStyle(.plain)
    }
}

struct Row<Trailing: View>: View {
    let title: String
    let detail: String
    var muted = false
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.palette) var pal
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Fonts.serif(18, bold: true))
                    Text(detail).font(Fonts.ui(13)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                trailing()
            }
            .padding(.vertical, 12).contentShape(Rectangle())
            Rectangle().fill(pal.ink).frame(height: 1)
        }
        .foregroundStyle(muted ? pal.muted : pal.ink)
    }
}

struct DeviceRow: View {
    let d: DeviceInfo
    let thisMac: Bool
    @Environment(\.palette) var pal
    var body: some View {
        Row(title: d.name.isEmpty ? "Unnamed device" : d.name,
            detail: "\(d.kind)\(d.model.isEmpty ? "" : " · \(d.model)") · \(thisMac ? "this Mac" : "seen \(When.ago(d.lastSeen))")") {
            HStack(spacing: 10) {
                if d.isOwner { Tag(text: "Owner", solid: true) }
                Text("›").font(Fonts.mono(18)).foregroundStyle(pal.muted)
            }
        }
    }
}

struct ThisMacCard: View {
    @ObservedObject var model: AccessModel
    @Environment(\.palette) var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccessSectionHead(title: "This Mac", detail: model.paired == nil ? "Not paired" : "Paired")
            if let p = model.paired { paired(p) } else { unpaired }
        }
    }

    private func paired(_ p: PairedDevice) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connected to \(p.libraryName)").font(Fonts.serif(20, bold: true)).padding(.vertical, 10)
            KV(rows: [("This Mac", p.name), ("Role", p.isOwner ? "Owner" : "Reader"),
                      ("Can", p.scopes.compactMap { DeviceScope(rawValue: $0)?.label ?? ($0 == "devices" ? "Approve and remove devices" : $0) }.joined(separator: "\n")),
                      ("Addresses", p.origins.map { $0.host ?? "" }.joined(separator: "\n")),
                      ("Library key", p.pin.map { "\($0.grouped.prefix(19))…\nChecked on every connection" }
                                        ?? (p.origins[0].scheme == "http" ? "None. Plain HTTP on this Mac, for testing only." : "Checked by the system's certificates")),
                      ("Since", When.day(p.pairedAt))])
            Text("This Mac keeps its own access key in a private file. It never shows the key.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.vertical, 10)
            InkButton(title: "Disconnect this Mac", kind: .danger, wide: true) { model.confirm = .disconnectMac }.disabled(model.busy)
            InkButton(title: "Pair again", wide: true) { model.startPairing() }.disabled(model.busy).padding(.top, 8)
            Text("If an owner removed this Mac, pair it again. Its unsent changes stay and move over only for the same library.")
                .font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Make this Mac the library's first owner. The server printed a setup code in its terminal when it started.")
                .font(Fonts.ui(14)).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
            Field(label: "Library address", text: $model.address, placeholder: "books.example.org")
            Field(label: "Name this Mac", text: $model.macName)
            Field(label: "Setup code from the server terminal", text: $model.setupCode, placeholder: "XXXX-XXXX", mono: true) { model.becomeOwner() }
            if let pin = model.setupStart?.pin {
                Note(text: "Library key: \(pin.grouped)\nCompare it with the key on the server terminal. Stop if they differ.")
                Check(title: "The keys match", on: $model.keysMatch)
            }
            InkButton(title: "Become the owner", kind: .solid, wide: true) { model.becomeOwner() }
                .disabled(model.busy || model.address.trimmingCharacters(in: .whitespaces).isEmpty || model.setupCode.isEmpty).padding(.top, 14)
            Text("The code works once, for 15 minutes. This Mac never saves it.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 8)
            Button("Pair as a reader instead") { model.setupMode = false; model.error = nil }.buttonStyle(.plain).font(Fonts.ui(13, bold: true)).underline().padding(.top, 8)
        }
    }

    private var unpaired: some View {
        if model.setupMode { return AnyView(setup) }
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            Text("Connect this Mac to your library. It shows a code, and an owner allows it on their phone.")
                .font(Fonts.ui(14)).padding(.top, 10).fixedSize(horizontal: false, vertical: true)
            Field(label: "Library address or link", text: $model.address, placeholder: "books.example.org or sanguine://library?…") { model.startPairing() }
            Field(label: "Name this Mac", text: $model.macName)
            InkButton(title: "Pair this Mac", kind: model.owner == nil ? .solid : .outline, wide: true) { model.startPairing() }
                .disabled(model.address.trimmingCharacters(in: .whitespaces).isEmpty).padding(.top, 14)
            Text("No password, and nothing secret to copy. A library link from the server operator names the library's key, so this Mac checks it from the start. Pairing needs HTTPS, or a library on this Mac.")
                .font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
            if model.owner == nil {
                Button("New library? Set it up with its setup code") { model.setupMode = true; model.error = nil }
                    .buttonStyle(.plain).font(Fonts.ui(13, bold: true)).underline().padding(.top, 8)
            }
        })
    }
}

struct PairingScreen: View {
    @ObservedObject var model: AccessModel
    @Environment(\.palette) var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackLink(title: "Devices") { model.cancelPairing() }
            switch model.pairState {
            case .asking:
                Title(kicker: "This Mac", title: "Asking the library for a code…", lede: "This takes a moment.")
            case .showing:
                if model.settingUp { Title(kicker: "This Mac", title: "Becoming the owner…", lede: "The setup code was accepted. This Mac is collecting its owner access.") }
                else if let p = model.pairing { showing(p) }
            case .denied:
                Title(kicker: "This Mac", title: "Not allowed", lede: "The owner said no. This Mac got no access.")
                InkButton(title: "Start again", kind: .solid) { model.startPairing() }
            case .expired:
                Title(kicker: "This Mac", title: "The code expired", lede: "Codes last 10 minutes, so an old photo of this screen is useless.")
                HStack(spacing: 10) {
                    InkButton(title: "Show a new code", kind: .solid) { model.startPairing() }
                    InkButton(title: "Cancel") { model.cancelPairing() }
                }
            case .failed(let why):
                Title(kicker: "This Mac", title: "Pairing stopped")
                Note(text: why, tone: .bad)
                HStack(spacing: 10) {
                    InkButton(title: "Try again", kind: .solid) { model.startPairing() }
                    InkButton(title: "Cancel") { model.cancelPairing() }
                }
            }
        }
    }

    private func showing(_ p: PairingStart) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Title(kicker: "This Mac · waiting", title: "Scan with your phone")
            HStack(alignment: .top, spacing: 28) {
                VStack(spacing: 6) {
                    if let img = QRCode.image(p.qr) {
                        Image(nsImage: img).interpolation(.none).resizable().frame(width: 232, height: 232)
                            .padding(10).background(Color.white).overlay(Rectangle().strokeBorder(pal.ink, lineWidth: 1))
                            .accessibilityLabel("QR code for pairing code \(UserCode.display(p.userCode))")
                    }
                    Text("Holds the address, key and code.\nNo password or token.").font(Fonts.mono(11)).foregroundStyle(pal.muted).multilineTextAlignment(.center)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(["Open Sanguine on your phone.", "Tap Devices, then Scan.", "Check that your phone shows this code:"].enumerated()), id: \.offset) { i, s in
                        HStack(spacing: 10) {
                            Text("\(i + 1)").font(Fonts.mono(13, bold: true)).frame(width: 24, height: 24).overlay(Rectangle().strokeBorder(pal.ink, lineWidth: 2))
                            Text(s).font(Fonts.ui(15))
                        }
                        .padding(.vertical, 6)
                    }
                    Text(UserCode.display(p.userCode)).font(Fonts.mono(44, bold: true)).tracking(6).foregroundStyle(pal.accent)
                        .padding(.vertical, 12).textSelection(.enabled)
                        .accessibilityLabel("Code \(p.userCode.map(String.init).joined(separator: " "))")
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("Ends in \(When.left(p.expires, now: ctx.date)). No camera? Tap Enter code on the phone.").font(Fonts.ui(14))
                    }
                    Note(text: p.origin.scheme == "http"
                         ? "Library on this Mac at \(p.origin.host ?? ""), without TLS. Use this only for testing."
                         : p.pin == nil
                         ? "Library at \(p.origin.host ?? ""). The system's certificates vouch for it."
                         : p.pinFromLink
                         ? "Library at \(p.origin.host ?? ""), key \(p.pin!.grouped.prefix(19))…\nThe library answered with the key in your link. No owner yet? The operator approves this code on the server terminal."
                         : "Library at \(p.origin.host ?? ""), key \(p.pin!.grouped.prefix(19))…\nYour phone checks that this key is really your library's.")
                        .padding(.top, 8)
                    HStack(spacing: 10) {
                        InkButton(title: "Cancel") { model.cancelPairing() }
                        InkButton(title: "New code") { model.startPairing() }
                    }
                    .padding(.top, 8)
                }
                .frame(maxWidth: 520, alignment: .leading)
            }
        }
    }
}

struct ReviewScreen: View {
    @ObservedObject var model: AccessModel
    let p: WaitingPairing
    @Environment(\.palette) var pal

    var body: some View {
        let always = Binding.constant(true)
        VStack(alignment: .leading, spacing: 0) {
            BackLink(title: "Devices") { model.screen = .home }
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 0) {
                    Title(kicker: "Review", title: "Allow this device?")
                    AccessSectionHead(title: "Same code on the device?")
                    Text(UserCode.display(p.userCode)).font(Fonts.mono(34, bold: true)).tracking(4).foregroundStyle(pal.accent).padding(.vertical, 10)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        KV(rows: [("Device says", p.name.isEmpty ? "No name" : p.name), ("Model", p.model.isEmpty ? "Not given" : p.model),
                                  ("App", DeviceInfo.kind(clientID: p.clientID)),
                                  ("Asked from", "\(p.fromInternet ? "The internet" : "This network") · \(p.ip)"),
                                  ("Asked", When.age(p.age)),
                                  ("Ends in", p.expires.map { When.left($0, now: ctx.date) } ?? "10 min")],
                           bad: p.fromInternet ? ["Asked from"] : [])
                    }
                    if let pin = model.paired?.pin {
                        Note(text: "You typed this code, so no scan checked the device's library. Ask it to show its library key. It must read:\n\(pin.grouped)")
                    }
                    if p.fromInternet {
                        Note(text: "This request came over the internet. Allow it only if you hold this device now and it shows the same code.", tone: .bad)
                        Check(title: "I am holding this device", on: $model.held)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Field(label: "Name", text: $model.reviewName)
                    AccessSectionHead(title: "It can")
                    Check(title: DeviceScope.books.label, detail: "Always on for a reader", on: always, disabled: true)
                    Check(title: DeviceScope.sync.label, on: $model.allowSync)
                    Check(title: DeviceScope.import.label, detail: "Off by default", on: $model.allowImport)
                    Text("Readers can never approve or remove devices, or manage agents.").font(Fonts.ui(13)).foregroundStyle(pal.muted).padding(.vertical, 8)
                    HStack(spacing: 10) {
                        InkButton(title: "Deny", kind: .danger, wide: true) { model.deny(p) }
                        InkButton(title: "Allow", kind: .solid, wide: true) { model.allow(p) }.disabled(p.fromInternet && !model.held)
                    }
                    .disabled(model.busy).padding(.top, 6)
                }
                .frame(width: 380)
            }
        }
    }
}

struct ResultScreen: View {
    @ObservedObject var model: AccessModel
    let title: String
    let note: String
    let good: Bool
    let scopes: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Title(kicker: "Devices", title: title)
            Note(text: note, tone: good ? .good : .plain).frame(maxWidth: 560)
            if good {
                KV(rows: [("Can", scopes.compactMap { DeviceScope(rawValue: $0)?.label }.joined(separator: "\n")), ("Remove", "Any time, from Devices")]).frame(maxWidth: 560)
            }
            InkButton(title: "Done", kind: .solid) { model.screen = .home }.padding(.top, 14)
        }
    }
}

struct DeviceScreen: View {
    @ObservedObject var model: AccessModel
    let id: String
    @Environment(\.palette) var pal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackLink(title: "Devices") { model.screen = .home }
            if let d = model.devices.first(where: { $0.id == id }) { detail(d) } else {
                Title(kicker: "Device", title: "Removed", lede: "This device is no longer on the library.")
            }
        }
    }

    private func detail(_ d: DeviceInfo) -> some View {
        let mac = d.id == model.paired?.deviceID
        let lastOwner = d.isOwner && model.devices.filter(\.isOwner).count == 1
        return HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                Title(kicker: "Device", title: d.name.isEmpty ? "Unnamed device" : d.name)
                KV(rows: [("Kind", d.kind + (d.model.isEmpty ? "" : " · \(d.model)")), ("Role", d.isOwner ? "Owner" : "Reader"),
                          ("Allowed by", d.approvedBy.isEmpty ? "Not recorded" : d.approvedBy == "legacy" ? "Legacy app token" : d.approvedBy),
                          ("Last seen", "\(mac ? "Now" : When.ago(d.lastSeen))\(d.lastSeenVia.isEmpty ? "" : " · \(d.lastSeenVia == "lan" ? "home network" : d.lastSeenVia == "public" ? "internet" : d.lastSeenVia)")")])
                AccessSectionHead(title: "It can")
                Text(d.scopes.map { DeviceScope(rawValue: $0)?.label ?? ($0 == "devices" ? "Approve and remove devices" : $0) }.joined(separator: "\n"))
                    .font(Fonts.ui(14)).padding(.vertical, 10)
                if mac { Note(text: "This is the Mac you are using.") }
                if lastOwner { Note(text: "This is the only owner. Add another owner before you remove it.") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Field(label: "Name", text: $model.renameText) { model.rename(d.id) }
                InkButton(title: "Rename", wide: true) { model.rename(d.id) }.padding(.top, 10)
                    .disabled(model.busy || model.renameText.trimmingCharacters(in: .whitespaces) == d.name)
                AccessSectionHead(title: "Remove")
                Text("It stops syncing at once. If it is offline, it stops at its next connection. Books already on it stay.")
                    .font(Fonts.ui(14)).padding(.vertical, 10).fixedSize(horizontal: false, vertical: true)
                InkButton(title: "Remove from library", kind: .danger, wide: true) { model.confirm = .removeDevice(d.id) }
                    .disabled(model.busy || lastOwner)
            }
            .frame(width: 380)
        }
    }
}

struct ConfirmView: View {
    @ObservedObject var model: AccessModel
    let confirm: AccessModel.Confirm
    @Environment(\.palette) var pal

    var body: some View {
        ZStack {
            pal.ink.opacity(0.45).ignoresSafeArea().onTapGesture { model.confirm = nil }
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(Fonts.serif(24, bold: true))
                Text(message).font(Fonts.ui(15)).fixedSize(horizontal: false, vertical: true)
                if case .revokeGrant = confirm { Check(title: "Also discard its waiting drafts", detail: "Otherwise they stay for you, marked “revoked”.", on: $model.discardDrafts) }
                HStack(spacing: 10) {
                    Spacer()
                    InkButton(title: keep) { model.confirm = nil }.keyboardShortcut(.cancelAction)
                    InkButton(title: act, kind: .solid) { perform() }
                }
                .padding(.top, 6)
            }
            .padding(20).frame(width: 460)
            .background(pal.paper)
            .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: pal.rule))
        }
    }

    private var grant: AgentGrant? { if case .revokeGrant(let id) = confirm { return model.agents.first { $0.id == id } }; return nil }
    private var device: DeviceInfo? { if case .removeDevice(let id) = confirm { return model.devices.first { $0.id == id } }; return nil }

    private var title: String {
        switch confirm {
        case .removeDevice: return "Remove \(device?.name ?? "this device")?"
        case .disconnectMac: return "Disconnect this Mac?"
        case .revokeGrant: return grant?.state() == .waiting ? "Cancel this code?" : "Revoke \(grant?.name ?? "this agent")?"
        }
    }
    private var message: String {
        switch confirm {
        case .removeDevice: return "It stops syncing at once. Books already on it stay; the server cannot delete them. You can't undo this. To use it again, pair it again."
        case .disconnectMac: return "It stops syncing and deletes its access key. Books on this Mac stay. Unsent highlights stay on this Mac."
        case .revokeGrant: return grant?.state() == .waiting ? "The code stops working now. No agent has connected." : "Its token stops working now, on every route. You cannot undo this. Connect again to give access."
        }
    }
    private var keep: String { if case .revokeGrant = confirm { return "Keep" }; return "Cancel" }
    private var act: String {
        switch confirm {
        case .removeDevice: return "Remove"
        case .disconnectMac: return "Disconnect"
        case .revokeGrant: return grant?.state() == .waiting ? "Cancel code" : "Revoke"
        }
    }
    private func perform() {
        switch confirm {
        case .removeDevice(let id): model.remove(id)
        case .disconnectMac: model.disconnectMac()
        case .revokeGrant(let id): model.revokeGrant(id)
        }
    }
}

// MARK: - Agents

private let never: [(String, String)] = [
    ("Book text and EPUB files", "Never sent"), ("Original covers", "Never sent"), ("Highlights, notes and words", "Never sent"),
    ("Your place and progress", "Never sent"), ("Edit, trash or import books", "Only you"), ("Accept drafts or change access", "Only you"),
]

struct NeverList: View {
    @Environment(\.palette) var pal
    var body: some View {
        VStack(spacing: 0) {
            AccessSectionHead(title: "Never available to agents")
            ForEach(never, id: \.0) { t, w in
                HStack {
                    Text(t).font(Fonts.ui(14, bold: true))
                    Spacer()
                    Text(w).font(Fonts.mono(12)).foregroundStyle(pal.muted)
                }
                .padding(.vertical, 9)
                Rectangle().fill(pal.ink).frame(height: 1)
            }
        }
    }
}

struct AgentsHome: View {
    @ObservedObject var model: AccessModel
    @Environment(\.palette) var pal

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                Title(kicker: "Settings › Automation", title: "Agents draft. You decide.",
                      lede: "An agent can read details of the books you choose and send drafts. It never reads your books, notes or place. Nothing changes until you accept it.")
                if model.owner == nil {
                    Note(text: model.paired != nil ? "This Mac is a reader. Only an owner manages agents." : "Only an owner manages agents. Pair this Mac as an owner, or use an owner's phone.")
                } else {
                    InkButton(title: "Connect an agent", kind: .solid) { model.startConnect() }.padding(.top, 6)
                    let live = model.agents.filter { $0.state() == .connected }.count
                    AccessSectionHead(title: "Your agents", detail: model.agents.isEmpty ? "" : "\(live) connected")
                    if model.agents.isEmpty && model.loaded {
                        VStack(spacing: 6) {
                            Text("No agents. Automation is off until you connect one.").font(Fonts.ui(15, bold: true))
                            Text("Each agent gets its own access. Revoking one does not affect your devices or other agents.").font(Fonts.ui(13)).foregroundStyle(pal.muted)
                        }
                        .frame(maxWidth: .infinity).padding(28)
                        .overlay(Rectangle().strokeBorder(pal.ink, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .padding(.top, 18)
                    }
                    ForEach(model.agents) { AgentCard(model: model, a: $0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                NeverList()
                AccessSectionHead(title: "How access works")
                KV(rows: [("What it can do", "Read or draft only"), ("Which books", "A fixed list. New books stay out."), ("How long", "1 hour to 30 days"), ("Revoke", "At once. Drafts stay for you.")])
                Text("Devices pair in Devices. Agents never see devices.").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 12)
            }
            .frame(width: 380)
        }
    }
}

struct AgentCard: View {
    @ObservedObject var model: AccessModel
    let a: AgentGrant
    @Environment(\.palette) var pal

    var body: some View {
        let st = a.state()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(a.name).font(Fonts.serif(22, bold: true))
                Tag(text: st.rawValue, solid: st == .connected, off: st == .ended || st == .revoked)
            }
            KV(rows: [("Can", a.operations.map { AgentOperation(rawValue: $0)?.title ?? $0 }.joined(separator: " · ")),
                      ("Books", "\(a.editions) book\(a.editions == 1 ? "" : "s"), fixed when created"),
                      (st == .revoked ? "Revoked" : st == .ended ? "Ended" : "Ends", st == .revoked ? "Access removed" : a.expires.map { st == .ended ? When.day($0) : "\(When.day($0)) (in \(When.left($0)))" } ?? "Not given"),
                      ("Token", st == .revoked || st == .ended ? "No longer works"
                                : a.last4.map { "Ends …\($0). Sanguine keeps only its SHA-256." } ?? "Not connected yet")])
            if st != .revoked && st != .ended {
                InkButton(title: st == .waiting ? "Cancel code" : "Revoke", kind: .danger) { model.confirm = .revokeGrant(a.id) }.disabled(model.busy)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: pal.rule))
        .padding(.top, 14)
    }
}

struct ConnectScreen: View {
    @ObservedObject var model: AccessModel
    @Environment(\.palette) var pal

    var body: some View {
        let books = model.liveBooks
        VStack(alignment: .leading, spacing: 0) {
            BackLink(title: "Agents") { model.screen = .home }
            Title(kicker: "", title: "Connect an agent")
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 0) {
                    step(1, "Name it") {
                        Field(label: "Agent name", text: $model.agentName)
                        Text("You see this name in the activity list and on its drafts.").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 6)
                    }
                    step(2, "What it can do") {
                        ForEach(AgentOperation.allCases, id: \.self) { op in
                            Check(title: op.title, detail: op.detail + (op.sends ? " Sends: details of the books below." : " Sends nothing. Receives drafts."),
                                  on: Binding(get: { model.agentOps.contains(op) }, set: { if $0 { model.agentOps.insert(op) } else { model.agentOps.remove(op) } }))
                        }
                        Text("Never: book text, files, covers, notes, your place, or changes to your library.").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 4)
                    }
                    step(3, "Which books") {
                        if books.isEmpty {
                            Note(text: "No library books yet. Sync with the library, then come back.")
                        } else {
                            let all = Set(books.map(\.digest))
                            Check(title: "Every book in the library today", detail: "All \(books.count). Books you add later stay out.",
                                  on: Binding(get: { model.agentBooks == all }, set: { model.agentBooks = $0 ? all : [] }))
                            FlowChips(books: books, picked: $model.agentBooks)
                        }
                    }
                    step(4, "Access ends") {
                        HStack(spacing: 0) {
                            ForEach(GrantLength.allCases, id: \.self) { l in
                                Button { model.agentLength = l } label: {
                                    Text(l.label).font(Fonts.ui(14, bold: true)).padding(.horizontal, 16).frame(minHeight: 42)
                                        .foregroundStyle(model.agentLength == l ? pal.paper : pal.ink)
                                        .background(model.agentLength == l ? pal.ink : pal.paper)
                                        .overlay(alignment: .leading) { Rectangle().fill(pal.ink).frame(width: 1) }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: pal.rule))
                        Text("Ends \(When.day(Date().addingTimeInterval(Double(model.agentLength.rawValue)))). You can revoke sooner.").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                summary(books).frame(width: 380)
            }
        }
    }

    private func step<C: View>(_ n: Int, _ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Text("\(n)").font(Fonts.serif(26, bold: true)).foregroundStyle(pal.accent).frame(width: 26, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(Fonts.serif(19, bold: true))
                    c()
                }
            }
            .padding(.vertical, 18)
            Rectangle().fill(pal.ink).frame(height: 1)
        }
    }

    private func summary(_ books: [ServerBook]) -> some View {
        let ops = AgentOperation.allCases.filter { model.agentOps.contains($0) }
        let n = model.agentEditions.count
        let name = model.agentName.trimmingCharacters(in: .whitespaces)
        let can = ops.isEmpty ? "do nothing yet" : ops.map { $0.title.lowercased() }.joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 8) {
            Text("SUMMARY").font(Fonts.mono(11, bold: true)).tracking(1.2).foregroundStyle(pal.accent)
            Text("\(name.isEmpty ? "This agent" : name) can \(can) for \(n) book\(n == 1 ? "" : "s") until \(When.day(Date().addingTimeInterval(Double(model.agentLength.rawValue)))).")
                .font(Fonts.serif(18, bold: true)).fixedSize(horizontal: false, vertical: true)
            Text(books.filter { model.agentBooks.contains($0.digest) }.map(\.title).joined(separator: " · ").nilIfEmpty ?? "No books chosen")
                .font(Fonts.mono(12)).foregroundStyle(pal.muted).lineLimit(4)
            if ops.contains(where: \.sends) { Note(text: "The agent may send these book details to its model provider.", tone: .bad) }
            InkButton(title: "Create connect code", kind: .solid, wide: true) { model.createGrant() }.disabled(model.agentReady != nil || model.busy)
            Text(model.agentReady ?? "The code works once, for 10 minutes.").font(Fonts.mono(12)).foregroundStyle(pal.muted)
        }
        .padding(18)
        .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: pal.rule))
    }
}

struct FlowChips: View {
    let books: [ServerBook]
    @Binding var picked: Set<String>
    @Environment(\.palette) var pal
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(books, id: \.digest) { b in
                let on = picked.contains(b.digest)
                Button { if on { picked.remove(b.digest) } else { picked.insert(b.digest) } } label: {
                    Text(b.title).font(Fonts.mono(12, bold: true)).lineLimit(1).padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .foregroundStyle(on ? pal.paper : pal.ink).background(on ? pal.ink : pal.paper)
                        .overlay(Rectangle().strokeBorder(pal.ink, lineWidth: 1)).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.top, 6)
    }
}

struct CodeScreen: View {
    @ObservedObject var model: AccessModel
    let code: ConnectCode
    let name: String
    @Environment(\.palette) var pal

    var body: some View {
        let server = model.owner?.origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "https://books.example.org"
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 0) {
                Title(kicker: "\(name) · waiting", title: "Connect on the agent's computer")
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let live = code.expires > ctx.date
                    VStack(alignment: .leading, spacing: 6) {
                        Text(live ? code.display : "––––-––––").font(Fonts.mono(44, bold: true)).tracking(6).foregroundStyle(pal.accent).padding(.vertical, 12)
                            .textSelection(.enabled)
                        Text(live ? "Works once. Ends \(When.hm(code.expires)) (in \(When.left(code.expires, now: ctx.date))). Five wrong tries pause connections from that address for 10 minutes."
                                  : "This code ended. Revoke the agent and make a new one.")
                            .font(Fonts.mono(12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                AccessSectionHead(title: "On the agent's computer")
                Text("sanguine agent connect --server \(server)\n# Connect code: ········· (hidden, not saved in history)")
                    .font(Fonts.mono(12.5)).foregroundStyle(pal.paper).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(pal.ink)
                    .padding(.vertical, 8).textSelection(.enabled)
                Text("Enter the code at the hidden prompt. Keep it out of commands and AI chats. The tool saves the token in a private file. This Mac never sees the token.")
                    .font(Fonts.mono(12)).foregroundStyle(pal.muted).fixedSize(horizontal: false, vertical: true)
                InkButton(title: "Done", kind: .solid) { model.doneWithCode() }.padding(.top, 14)
                Text("The code disappears from this Mac when you leave.").font(Fonts.mono(12)).foregroundStyle(pal.muted).padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                AccessSectionHead(title: "The exchange")
                KV(rows: [("Letters", "BCDFGHJKLMNPQRSTVWXZ"), ("Life", "10 min, one use"), ("Rate", "10 tries a minute for each address"), ("Logs", "Never the code or token")])
            }
            .frame(width: 380)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

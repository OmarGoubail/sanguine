import SwiftUI

/// Pairs this iPhone with a private Sanguine library, shows the connection, and disconnects.
/// Signed out, the app still reads and imports local books; this screen is optional.
struct PairingView: View {
    @Bindable var connection: PhoneConnection
    let close: () -> Void
    @State private var address = ""
    @State private var setupCode = ""
    @State private var trustedPin = ""
    @State private var selfSigned = false
    @State private var settingUp = false
    @State private var confirmDisconnect = false

    private var connected: Bool { connection.libraryName != nil && !connection.revoked }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let code = connection.code {
                        waiting(code)
                    } else if connected {
                        connectedView
                    } else {
                        signedOut
                    }
                    statusLine
                }
                .padding(Ink.margin)
            }
        }
        .background(Ink.paper.ignoresSafeArea())
        .foregroundStyle(Ink.ink)
        .confirmationDialog("Disconnect this iPhone?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await connection.disconnect() } }
        } message: {
            Text("Books and highlights stay on this iPhone. Unsent changes wait until you pair with the same library again.")
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Library server").font(Ink.serif(28, .bold, relativeTo: .title)).foregroundStyle(Ink.red)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.title3).frame(width: 44, height: 44) }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("close-pairing")
            }
            .padding(.leading, Ink.margin).padding(.trailing, 6)
            .frame(minHeight: 56)
            Rectangle().fill(Ink.ink).frame(height: Ink.rule)
        }
    }

    // MARK: States

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isLink: Bool { trimmedAddress.lowercased().hasPrefix("sanguine://") }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 14) {
            if connection.revoked {
                SectionLabel(text: "Access removed")
                Text("An owner removed this iPhone from \(connection.libraryName ?? "the library"). Your books and highlights stay here. Pair again to sync.")
            } else {
                SectionLabel(text: "Pair this iPhone")
                Text("Connect to your own Sanguine library to download books and continue where you left off on your Mac. An owner allows this iPhone with a code.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Library address or sanguine:// link", text: $address)
                .textContentType(.URL).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.horizontal, 12).frame(minHeight: 48)
                .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
                .accessibilityLabel("Library address")
                .accessibilityIdentifier("server-address")
            if settingUp && !isLink {
                TextField("Setup code from the server", text: $setupCode)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(.horizontal, 12).frame(minHeight: 48)
                    .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
                    .accessibilityIdentifier("setup-code")
                Text("For a new library only. The server printed it when it started. This iPhone never saves it.")
                    .font(.footnote).foregroundStyle(Ink.muted)
            }
            if selfSigned && !isLink {
                TextField("Fingerprint the server shows", text: $trustedPin, axis: .vertical)
                    .font(Ink.mono(15))
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .padding(12).frame(minHeight: 48)
                    .overlay(Rectangle().stroke(Ink.ink, lineWidth: Ink.hair))
                    .accessibilityLabel("Server fingerprint")
                    .accessibilityIdentifier("server-pin")
                Text("Type it from the server's screen. Sanguine connects only if the certificate matches.")
                    .font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Button(connection.revoked ? "Pair again" : "Pair this iPhone") {
                Task {
                    // A pasted library link carries its own origin and certificate pin.
                    await connection.pair(address: trimmedAddress, setupCode: settingUp && !isLink ? setupCode : "",
                                          trustedPin: selfSigned && !isLink ? trustedPin : "")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(connection.busy || trimmedAddress.isEmpty)
            .accessibilityIdentifier("pair")
            if !isLink {
                Button(settingUp ? "Pair as a reader instead" : "New library? Become its owner") { settingUp.toggle() }
                    .buttonStyle(OutlineButtonStyle())
                Button(selfSigned ? "My server has a trusted certificate" : "Self-signed server? Enter its fingerprint") {
                    selfSigned.toggle()
                }
                .buttonStyle(OutlineButtonStyle())
            }
            Text("No password, and nothing secret to copy. Pairing needs HTTPS, or a server on this device for testing.")
                .font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func waiting(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel(text: "Waiting for an owner")
            Text("On your Mac, open Devices and enter this code. The code lasts 10 minutes.")
                .fixedSize(horizontal: false, vertical: true)
            Text(code).font(Ink.mono(34, .bold)).tracking(4).foregroundStyle(Ink.red)
                .minimumScaleFactor(0.5).lineLimit(1)
                .textSelection(.enabled)
                .accessibilityLabel("Code \(code.filter { $0 != "-" }.map(String.init).joined(separator: " "))")
                .accessibilityValue(code)
                .accessibilityIdentifier("pairing-code")
            HStack(spacing: 10) {
                ProgressView().tint(Ink.muted)
                Text("This screen updates when the owner allows this iPhone.").font(.footnote).foregroundStyle(Ink.muted)
            }
            Button("Cancel") { connection.cancelPairing() }.buttonStyle(OutlineButtonStyle())
                .accessibilityIdentifier("cancel-pairing")
        }
    }

    private var connectedView: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel(text: "Connected")
            Text(connection.libraryName ?? "").font(Ink.serif(24, relativeTo: .title2))
                .accessibilityIdentifier("library-name")
            if connection.mismatch {
                Text("This is a different library from the one this iPhone used before. Changes made for the other library are kept and not sent here.")
                    .foregroundStyle(Ink.red).fixedSize(horizontal: false, vertical: true)
            }
            if connection.waiting > 0 {
                Text("\(connection.waiting) \(connection.waiting == 1 ? "change waits" : "changes wait") to be sent.")
                    .foregroundStyle(Ink.muted)
            }
            ForEach(connection.positionConflicts) { book in
                choice(title: book.title,
                       detail: "Your place changed on this iPhone and on another device.",
                       mine: "Keep this iPhone's place", theirs: "Use the other place",
                       id: "position-\(book.id)") { connection.resolvePosition(book, keepMine: $0) }
            }
            ForEach(connection.highlightConflicts, id: \.self) { id in
                choice(title: conflictedQuote(id).map { "\u{201C}\($0)\u{201D}" } ?? "A highlight",
                       detail: "This highlight changed on this iPhone and on another device.",
                       mine: "Keep this iPhone's version", theirs: "Use the other version",
                       id: "highlight-\(id)") { connection.resolveHighlight(id, keepMine: $0) }
            }
            Button("Sync now") { Task { await connection.sync() } }.buttonStyle(PrimaryButtonStyle())
                .disabled(connection.busy)
                .accessibilityIdentifier("sync-now")
            Button("Disconnect this iPhone") { confirmDisconnect = true }.buttonStyle(OutlineButtonStyle())
                .accessibilityIdentifier("disconnect")
        }
    }

    /// A change made in two places. Sanguine never picks for the reader.
    private func choice(title: String, detail: String, mine: String, theirs: String, id: String,
                        resolve: @escaping (Bool) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Ink.serif(18, relativeTo: .headline)).lineLimit(3)
            Text(detail).font(.footnote).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Button(mine) { resolve(true) }.buttonStyle(OutlineButtonStyle()).accessibilityIdentifier("\(id)-mine")
            Button(theirs) { resolve(false) }.buttonStyle(OutlineButtonStyle()).accessibilityIdentifier("\(id)-theirs")
        }
        .padding(12)
        .overlay(Rectangle().stroke(Ink.red, lineWidth: Ink.hair))
        .accessibilityElement(children: .contain)
    }

    private func conflictedQuote(_ id: String) -> String? {
        connection.books.lazy.compactMap { connection.highlights.get($0.digest, id)?.quote }.first
    }

    private var statusLine: some View {
        Text(connection.status).font(Ink.mono(12)).foregroundStyle(Ink.muted)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sync-status")
    }
}

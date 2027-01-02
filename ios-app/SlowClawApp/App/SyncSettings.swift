import SwiftUI
import UIKit

/// Behind Settings: signing in to sync, the local view for a computer, and the key. Few people need it, and then once.
struct SyncSettings: View {
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var local: LocalServer
    @State private var email = ""
    @State private var password = ""
    @State private var useEmail = false
    @State private var useBackupKey = false
    @State private var backupKey = ""
    @State private var revealedKey: String?
    @State private var confirmReveal = false
    @State private var busy = false
    @State private var message: String?
    @State private var confirmSignOut = false
    @State private var copied: String?

    var body: some View {
        Form {
            if !cloud.phoneOnly { syncSection }
            // The local view is for journals that sync.
            if cloud.syncs { browserSection }
            if cloud.signedIn { keySection }
        }
        .navigationTitle(cloud.phoneOnly ? "My key" : "Sync and browsers")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Sync

    @ViewBuilder private var syncSection: some View {
        Section {
            if cloud.session != nil {
                LabeledContent("Signed in", value: cloud.accountLabel)
                HStack {
                    Button("Sync now") { Task { await cloud.sync() } }
                        .disabled(cloud.syncing)
                    Spacer()
                    if cloud.syncing { ProgressView() }
                    else if let last = cloud.lastSynced {
                        Text(last.formatted(.relative(presentation: .named)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let status = cloud.status {
                    Text(status).font(.footnote).foregroundStyle(.orange)
                }
                Link("Open slowclaw.social", destination: URL(string: "https://slowclaw.social")!)
                Button("Sign out", role: .destructive) { confirmSignOut = true }
                    .confirmationDialog("Sign out of sync?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) { cloud.signOut() }
                        Button("Stay signed in", role: .cancel) {}
                    } message: {
                        Text("Your journals stay on this iPhone. They stop syncing to slowclaw.social until you sign in again.")
                    }
            } else {
                Button {
                    run { try await cloud.signInWithKey() }
                } label: {
                    Label("Sign in with this iPhone's key", systemImage: "key")
                }
                .disabled(busy)
                DisclosureGroup("Use email and password", isExpanded: $useEmail) {
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                    HStack {
                        Button("Sign in") { run { try await cloud.signIn(email: email, password: password) } }
                        Spacer()
                    }
                    .buttonStyle(.borderless)
                    .disabled(busy || email.isEmpty || password.count < 6)
                    Button("Forgot password") {
                        run {
                            try await cloud.sendPasswordReset(email: email)
                            message = "Password reset email sent."
                        }
                    }
                    .font(.footnote)
                    .disabled(busy || email.isEmpty)
                }
                DisclosureGroup("Use a backed-up key", isExpanded: $useBackupKey) {
                    TextField("nsec1…", text: $backupKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .font(.callout.monospaced())
                    Button("Sign in with this key") {
                        run {
                            try NostrIdentity.restore(backupKey)
                            backupKey = ""; revealedKey = nil
                            try await cloud.signInWithKey()
                        }
                    }
                    .disabled(busy || backupKey.isEmpty)
                }
                if busy { ProgressView() }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } footer: {
            Text(cloud.session == nil
                 ? "Only for reading your journals at slowclaw.social. Text is synced, recordings stay on this iPhone."
                 : "Only text is synced. Recordings stay on this iPhone.")
        }
    }

    // MARK: - Browsers

    @ViewBuilder private var browserSection: some View {
        Section {
            Toggle("View on a computer, without the cloud", isOn: Binding(get: { local.enabled }, set: { local.enabled = $0 }))
            if local.enabled {
                if local.running {
                    if local.addresses.isEmpty {
                        Text("Connect this iPhone to Wi-Fi to get an address.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(local.addresses, id: \.self) { address in
                        let url = "http://\(address):\(LocalServer.port)"
                        HStack {
                            Text(url).font(.callout.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = url
                                copied = url
                            } label: { Image(systemName: copied == url ? "checkmark" : "doc.on.doc") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(copied == url ? "Copied" : "Copy address")
                                .sensoryFeedback(.success, trigger: copied)
                        }
                    }
                } else if let error = local.error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                } else {
                    ProgressView()
                }
                if local.pairedCount > 0 {
                    Button("Forget \(local.pairedCount) paired \(local.pairedCount == 1 ? "browser" : "browsers")", role: .destructive) {
                        local.forgetBrowsers()
                    }
                }
            }
        } footer: {
            if local.enabled {
                Text("Open the address on a computer on the same Wi-Fi, then scan the code it shows (in Settings). Keep SlowClaw open meanwhile, and use a network you trust.")
            }
        }
    }

    // MARK: - Key

    private var keySection: some View {
        Section {
            if let revealedKey {
                Text(revealedKey).font(.callout.monospaced()).textSelection(.enabled)
                Button { UIPasteboard.general.string = revealedKey } label: { Label("Copy key", systemImage: "doc.on.doc") }
            } else {
                Button { confirmReveal = true } label: { Label("Back up my key", systemImage: "key") }
                    .confirmationDialog("Show your secret key?", isPresented: $confirmReveal, titleVisibility: .visible) {
                        Button("Show") { run { revealedKey = try NostrIdentity.nsec() } }
                    } message: {
                        Text("Make sure nobody can see your screen.")
                    }
            }
        } footer: {
            Text("This key signs you in, and is already in your iCloud Keychain. Anyone who has it can sign in as you.")
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        message = nil
        Task {
            do { try await action() } catch { message = error.localizedDescription }
            busy = false
        }
    }
}

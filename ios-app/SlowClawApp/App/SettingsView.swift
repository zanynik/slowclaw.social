import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var local: LocalServer
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""
    @State private var useEmail = false
    @State private var useBackupKey = false
    @State private var backupKey = ""
    @State private var revealedKey: String?
    @State private var confirmReveal = false
    @State private var busy = false
    @State private var message: String?
    @State private var scanning = false
    @State private var confirmSignOut = false
    @State private var copied: String?
    @State private var joining = false
    @State private var confirmDelete = false
    @State private var deleteWord = ""
    @State private var deleteMessage: String?
    @ObservedObject private var writer = OpenWriter.shared

    static let privacy = URL(string: "https://slowclaw.social/privacy/")!

    var body: some View {
        NavigationStack {
            Form {
                if !cloud.syncs { feedSection }
                if !cloud.phoneOnly { syncSection }
                // The website and the local view are for journals that sync.
                if cloud.syncs {
                    browserSection
                    OpenModelSection()
                }
                if cloud.signedIn { keySection }
                if let reason = OnDeviceAI.unavailableReason {
                    Section("Apple Intelligence") { Text(reason).font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    ShareLink(item: exportText()) {
                        Label("Export all journals as text", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Link(destination: Self.privacy) { Label("Privacy", systemImage: "hand.raised") }
                    if cloud.signedIn {
                        Button(role: .destructive) { deleteWord = ""; confirmDelete = true } label: { Label("Delete my account", systemImage: "person.crop.circle.badge.minus") }
                            .disabled(busy)
                    }
                    if let deleteMessage { Text(deleteMessage).font(.footnote).foregroundStyle(.secondary) }
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $scanning) { BrowserSignInSheet() }
            .sheet(isPresented: $joining) { JoinSheet() }
            .alert("Delete your account?", isPresented: $confirmDelete) {
                TextField("Type DELETE", text: $deleteWord).textInputAutocapitalization(.characters).autocorrectionDisabled()
                Button("Delete", role: .destructive) { deleteAccount() }.disabled(deleteWord.trimmingCharacters(in: .whitespaces) != "DELETE")
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(cloud.syncs
                     ? "Everything on the server is deleted for good: synced journals, ideas, works and what you published. What is on this iPhone stays. Type DELETE to go on."
                     : "What you published, your public name and your account are deleted for good. Your journals and your Feed stay on this iPhone. Type DELETE to go on.")
            }
        }
    }

    // MARK: - The Feed of a phone-only account

    private var feedSection: some View {
        Section {
            if cloud.phoneOnly {
                Toggle("Make my Feed", isOn: $writer.enabled)
                if let s = writer.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                Button("Enter an invite code") { joining = true }
            } else {
                Button { joining = true } label: { Label("Turn on my Feed", systemImage: "sparkles.rectangle.stack") }
            }
        } header: {
            Text("Your Feed")
        } footer: {
            Text("Your journals, ideas and Feed stay on this iPhone. To make a piece, the iPhone locks the entry and what belongs to it, and sends it to \(SealedAI.modelName) in a sealed machine at Tinfoil, which it checks first. SlowClaw's server passes it on and cannot read it; it sees your account, the time, the size and the cost. Delete the app and they are gone, unless this iPhone has an iCloud backup.")
        }
    }

    private func deleteAccount() {
        busy = true
        deleteMessage = nil
        Task {
            do {
                try await cloud.deleteAccount()
                deleteMessage = "Your account is deleted."
            } catch { deleteMessage = "Your account was not deleted: \(error.localizedDescription)" }
            busy = false
        }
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
                    Label("Turn on sync with this iPhone", systemImage: "key")
                }
                .disabled(busy)
                DisclosureGroup("Use email and password instead", isExpanded: $useEmail) {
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
                        Button("Create account") {
                            run {
                                let immediate = try await cloud.signUp(email: email, password: password)
                                if !immediate { message = "Check your email to confirm, then sign in here." }
                            }
                        }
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
                DisclosureGroup("Use a backed-up key instead", isExpanded: $useBackupKey) {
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
        } header: {
            Text("Cloud sync")
        } footer: {
            Text(cloud.session == nil
                 ? "Syncs your journals and to-dos as text, so you can use slowclaw.social. Recordings stay on this iPhone. Already have an email account? Sign in with it to keep your data."
                 : "Only text is synced. Recordings stay on this iPhone.")
        }
    }

    // MARK: - Browsers

    @ViewBuilder private var browserSection: some View {
        Section {
            Button {
                scanning = true
            } label: {
                Label("Scan a browser's sign-in code", systemImage: "qrcode.viewfinder")
            }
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
        } header: {
            Text("Browsers")
        } footer: {
            Text(local.enabled
                 ? "Open the address on a computer on the same Wi-Fi, then scan the code it shows. Your journals go straight from this iPhone to that browser and nowhere else. Keep SlowClaw open while you use it, and use a network you trust."
                 : "Sign in at slowclaw.social by scanning its code, or turn on the local view to browse on a bigger screen with nothing going online.")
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
            Text("This key signs you in. It is already saved in your iCloud Keychain. For an extra copy, keep it in a password manager: anyone who has it can sign in as you.")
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

    private func exportText() -> String {
        store.visibleJournals.filter { $0.status == .ready }.map { j in
            return "# \(j.displayTitle)\n\(j.createdAt.formatted(date: .long, time: .shortened))\n\n\(j.body)"
        }.joined(separator: "\n\n---\n\n")
    }
}

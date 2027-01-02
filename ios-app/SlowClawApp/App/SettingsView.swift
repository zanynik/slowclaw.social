import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var cloud: CloudSync
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var scanning = false
    @State private var joining = false
    @State private var confirmDelete = false
    @State private var deleteWord = ""
    @State private var deleteMessage: String?
    @ObservedObject private var writer = OpenWriter.shared
    @AppStorage(OpenModel.privateKey) private var privateAI = false
    @AppStorage(OpenModel.makersKey) private var makers = false

    static let privacy = URL(string: "https://slowclaw.social/privacy/")!
    static let terms = URL(string: "https://slowclaw.social/terms/")!
    static let contact = "zanynik@gmail.com"

    var body: some View {
        NavigationStack {
            Form {
                feedSection
                if writer.mapsIdeas { DailyNoteSection() }
                AppLockSection()
                if cloud.signedIn { PublishSettings() }
                Section {
                    // The website says where to find this, so it stays on this page.
                    if cloud.syncs { Button { scanning = true } label: { Label("Scan a browser's sign-in code", systemImage: "qrcode.viewfinder") } }
                    NavigationLink { SyncSettings() } label: {
                        Label(cloud.phoneOnly ? "My key" : "Sync and browsers", systemImage: cloud.phoneOnly ? "key" : "arrow.triangle.2.circlepath")
                    }
                    NavigationLink { backupPage } label: { Label("Backup and export", systemImage: "externaldrive") }
                }
                Section {
                    Link(destination: Self.privacy) { Label("Privacy", systemImage: "hand.raised") }
                    Link(destination: Self.terms) { Label("Rules and terms", systemImage: "text.book.closed") }
                    Link(destination: URL(string: "mailto:\(Self.contact)?subject=SlowClaw")!) { Label("Contact and help", systemImage: "envelope") }
                    if cloud.signedIn {
                        Button(role: .destructive) { deleteWord = ""; confirmDelete = true } label: { Label("Delete my account", systemImage: "person.crop.circle.badge.minus") }
                            .disabled(busy)
                    }
                    if let deleteMessage { Text(deleteMessage).font(.footnote).foregroundStyle(.secondary) }
                } footer: { Text("Version \(Self.info("CFBundleShortVersionString")) (\(Self.info("CFBundleVersion")))") }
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

    private static func info(_ key: String) -> String { Bundle.main.infoDictionary?[key] as? String ?? "" }

    private var backupPage: some View {
        Form {
            BackupSection()
            Section {
                ShareLink(item: exportText()) { Label("Export all journals as text", systemImage: "square.and.arrow.up") }
            }
        }
        .navigationTitle("Backup and export")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - The Feed

    private var feedSection: some View {
        Section {
            if cloud.signedIn {
                Toggle("Make my Feed", isOn: $writer.enabled)
                if let s = writer.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                if cloud.phoneOnly { Button("Set up again, or use an invite code") { joining = true } }
            } else {
                Button { joining = true } label: { Label("Turn on my Feed", systemImage: "sparkles.rectangle.stack") }
            }
            if writer.enabled, !privateAI { Toggle("Painted pictures and computer voice", isOn: $makers) }
            Toggle("Private AI", isOn: $privateAI)
            NavigationLink("What is sent, and to whom") { sentPage }
            // Only what can be changed: a phone without Apple Intelligence has the open model for it.
            if let tip = OnDeviceAI.tip { Text(tip).font(.footnote).foregroundStyle(.secondary) }
        } header: { Text("Your Feed") }
    }

    private var sentPage: some View {
        ScrollView {
            Text((cloud.syncs ? "Your Feed is made on this iPhone and stays on it. Journals and ideas sync. " : "Your journals, ideas and Feed stay on this iPhone. ") + "To make a piece, or a title and to-dos when the iPhone cannot find them, it sends the entry and what belongs to it, and every few hours some older ideas and entries, \(OpenModel.handling(privateAI ? .sealed : .hosted)) Delete the app and \(cloud.syncs ? "your Feed is" : "they are") gone, unless you made a backup or this iPhone has an iCloud backup.")
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("What is sent")
        .navigationBarTitleDisplayMode(.inline)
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

    private func exportText() -> String {
        store.visibleJournals.filter { $0.status == .ready }.map { j in
            return "# \(j.displayTitle)\n\(j.createdAt.formatted(date: .long, time: .shortened))\n\n\(j.body)"
        }.joined(separator: "\n\n---\n\n")
    }
}

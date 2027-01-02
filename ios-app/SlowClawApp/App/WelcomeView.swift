import SwiftUI

/// Three short screens for someone new, then straight into a first recording.
struct WelcomeView: View {
    /// Set when it closes with "Record".
    @Binding var record: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private static let key = "slowclaw.welcomed"

    /// Only on a phone with no entries and no account, once.
    @MainActor static var isNeeded: Bool {
        !UserDefaults.standard.bool(forKey: key) && !CloudSync.shared.signedIn && Store.shared.visibleJournals.isEmpty
    }

    var body: some View {
        TabView(selection: $page) {
            screen("mic", "Just talk", "Say what is on your mind. SlowClaw writes it down, tidies it up and picks out your to-dos. Your recordings and journals are kept on this iPhone.") {
                next("Continue")
            }
            .tag(0)
            ScrollView {
                VStack(spacing: 20) {
                    heading("sparkles.rectangle.stack", "Watch it grow", "Your journals become ideas, short pieces, quote cards and voice clips, in a Feed only you can see.")
                    JoinFeed(offersCode: false) { page = 2 }
                    Button("Not now") { page = 2 }.foregroundStyle(.secondary)
                }
                .padding(28)
            }
            .scrollDismissesKeyboard(.interactively)
            .tag(1)
            screen("globe", "Publish only what you like", "Nothing leaves your Feed until you tap Publish on it. Then that one piece goes to the commons, where others can find it. You can take it out again.") {
                Button { finish(recording: true) } label: { Label("Make my first recording", systemImage: "mic.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                Button("Look around first") { finish(recording: false) }.foregroundStyle(.secondary)
            }
            .tag(2)
        }
        .tabViewStyle(.page)
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .interactiveDismissDisabled()
    }

    private func next(_ title: String) -> some View {
        Button { withAnimation { page += 1 } } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private func heading(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 54)).foregroundStyle(Color.accentColor).padding(.top, 40).accessibilityHidden(true)
            Text(title).font(.largeTitle.bold()).multilineTextAlignment(.center)
            Text(text).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private func screen(_ symbol: String, _ title: String, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(spacing: 20) {
            Spacer()
            heading(symbol, title, text)
            Spacer()
            actions()
        }
        .padding(28)
        .padding(.bottom, 36)
    }

    private func finish(recording: Bool) {
        UserDefaults.standard.set(true, forKey: Self.key)
        record = recording
        dismiss()
    }
}

/// Turns the Feed on: says what is sent and to whom, makes the account from the phone's key, and nothing syncs.
struct JoinFeed: View {
    /// Not on the first screens: the Feed is open to everyone, so a code only raises questions there.
    var offersCode = true
    var done: () -> Void
    @EnvironmentObject private var cloud: CloudSync
    @ObservedObject private var writer = OpenWriter.shared
    @AppStorage(OpenModel.privateKey) private var privateAI = false
    @State private var code = ""
    @State private var hasCode = false
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(OpenModel.welcomeInShort(privateAI ? .sealed : .hosted))
            DisclosureGroup("More about what is sent") {
                VStack(alignment: .leading, spacing: 10) {
                    Text(OpenModel.welcome(privateAI ? .sealed : .hosted))
                    Text("For Discover, general subjects, never your words, are looked up on the web. Discover's history lists every search.")
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            Button(action: join) {
                HStack { if busy { ProgressView() }; Text("Agree and turn on my Feed") }.frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(busy)
            if let problem { Text(problem).foregroundStyle(.orange) }
            HStack(spacing: 18) {
                Link("Privacy", destination: SettingsView.privacy)
                Link("Rules and terms", destination: SettingsView.terms)
            }
            if offersCode {
                DisclosureGroup("I have an invite code", isExpanded: $hasCode) {
                    TextField("Invite code", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.body.monospaced()).textFieldStyle(.roundedBorder)
                        .onSubmit(join)
                }
            }
        }
        .font(.footnote)
    }

    private func join() {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            do {
                if !cloud.signedIn { try await cloud.signInPrivately() }
                try await cloud.join(code: hasCode ? code.trimmingCharacters(in: .whitespaces) : "")
                // What was agreed to here names the painter and the voice, but not when it was about the sealed machine.
                if !privateAI { UserDefaults.standard.set(true, forKey: OpenModel.makersKey) }
                writer.enabled = true
                done()
            } catch { problem = error.localizedDescription }
            busy = false
        }
    }
}

/// In an empty Feed or Discover: the way to turn it on.
struct SetUpFeed: View {
    @EnvironmentObject private var cloud: CloudSync
    @State private var joining = false

    var body: some View {
        ContentUnavailableView {
            Label("Your Feed is off", systemImage: "sparkles.rectangle.stack")
        } description: {
            Text("Turn it on to see what your journals grow into, and what others made that suits it. Your journals stay on this iPhone.")
        } actions: {
            Button("Turn on my Feed") { joining = true }.buttonStyle(.borderedProminent)
        }
        .sheet(isPresented: $joining) { JoinSheet() }
    }
}

struct JoinSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { JoinFeed { dismiss() }.padding() }
                .navigationTitle("Turn on my Feed")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Once, for people who turned the Feed on before there were a painter and a voice. Whoever turns it on now says yes to all of it there.
struct MakersSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// The Feed is on, by the hosted way, and there is no answer yet.
    @MainActor static var isNeeded: Bool {
        OpenWriter.shared.mapsIdeas && OpenModel.route == .hosted && UserDefaults.standard.object(forKey: OpenModel.makersKey) == nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "paintpalette").font(.system(size: 44)).foregroundStyle(Color.accentColor).padding(.top, 32).accessibilityHidden(true)
                Text("Your stories, painted").font(.title.bold()).multilineTextAlignment(.center)
                Text("Picture stories now get real paintings, and now and then a voice tells a thought back to you.")
                    .font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Text(OpenModel.makers).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                Button { answer(true) } label: { Text("Agree").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("No, keep simple drawings") { answer(false) }.foregroundStyle(.secondary)
                Link("Privacy", destination: SettingsView.privacy).font(.footnote)
            }
            .padding(28)
        }
        // It comes only once, so it is answered and not swiped away by accident.
        .interactiveDismissDisabled()
    }

    private func answer(_ yes: Bool) {
        UserDefaults.standard.set(yes, forKey: OpenModel.makersKey)
        dismiss()
        if yes { OpenWriter.shared.kick() }
    }
}

/// On top of the Feed of a phone-only account: what is being made right now, and the question the last entry left open.
struct OpenStatus: View {
    @EnvironmentObject private var cloud: CloudSync
    @EnvironmentObject private var processor: Processor
    @ObservedObject private var writer = OpenWriter.shared

    var body: some View {
        if let no = writer.refused {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Label("Not made", systemImage: "hand.raised").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { writer.refused = nil } label: { Image(systemName: "xmark") }.foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                }
                Text(no.localizedDescription).font(.subheadline)
                if no.offersHelp {
                    Text("If you think about hurting yourself, please talk to someone now.").font(.subheadline)
                    Link("Find a helpline", destination: URL(string: "https://findahelpline.com")!).font(.subheadline)
                }
                Link("The rules", destination: URL(string: "https://slowclaw.social/terms/")!).font(.footnote)
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        }
        if cloud.phoneOnly || writer.mapsIdeas {
            if writer.working || processor.activity != nil {
                // The same words for every step, so that nothing on the screen keeps changing.
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Working on your Feed…") }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let s = writer.status {
                Text(s).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let q = writer.question {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(q).font(.system(.title3, design: .serif))
                        Spacer()
                        Button { writer.ask(nil) } label: { Image(systemName: "xmark") }.foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                    }
                    Button { RecordRequest.shared.answer(q) } label: { Label("Answer by talking", systemImage: "mic") }.buttonStyle(.bordered)
                }
                .buttonStyle(.borderless)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }
}

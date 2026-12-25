import SafariServices
import SwiftUI

/// What the list shows: everything, one role, or what was kept.
enum DiscoverFilter: Hashable {
    case all, role(FindRole), kept

    static let choices: [DiscoverFilter] = [.all] + FindRole.allCases.map { .role($0) } + [.kept]

    var label: String {
        switch self {
        case .all: return "All"
        case .role(let r): return r.label
        case .kept: return "Kept"
        }
    }
}

/// A few things from the outside world, each chosen for one of your ideas.
struct DiscoverView: View {
    @EnvironmentObject private var discover: DiscoverStore
    @EnvironmentObject private var cloud: CloudSync
    @ObservedObject private var writer = OpenWriter.shared
    @ObservedObject private var looker = OpenDiscover.shared
    @State private var filter: DiscoverFilter = .all
    @State private var reading: Find?
    @State private var openedAt: Date?
    @State private var noting: Find?
    @Environment(\.openURL) private var openURL

    private var shown: [Find] {
        switch filter {
        case .all: return discover.visible
        case .role(let r): return discover.visible.filter { $0.role == r }
        case .kept: return discover.kept
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if cloud.phoneOnly, let s = looker.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                    if discover.visible.isEmpty {
                        empty
                    } else {
                        chips
                        let items = shown
                        let new = filter == .kept ? items : items.filter { !discover.has(.opened, $0.id) }
                        let old = filter == .kept ? [] : items.filter { discover.has(.opened, $0.id) }
                        if items.isEmpty {
                            Text(filter == .kept ? "Nothing kept yet. Tap the bookmark on a find to keep it here."
                                                 : "Nothing here right now.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(new) { card($0) }
                        if !old.isEmpty {
                            Text("Opened").font(.headline).padding(.top, 8)
                            ForEach(old) { card($0) }
                        }
                    }
                    DiscoverStatus()
                }
                .padding()
            }
            .navigationTitle("Discover")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { DiscoverHistoryView() } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("History")
                }
            }
            .refreshable { await cloud.sync(); writer.kick() }
            .sheet(item: $reading, onDismiss: finishReading) { f in
                if let url = f.link { SafariView(url: url).ignoresSafeArea() }
            }
            .sheet(item: $noting) { FindNoteSheet(find: $0) }
        }
    }

    private func card(_ f: Find) -> some View {
        FindCard(find: f, open: { open(f) }, note: { noting = f })
    }

    @State private var lastRead: Find?

    private func open(_ f: Find) {
        guard let url = f.link else { return }
        discover.markOpened(f)
        if f.format == .video || f.format == .podcast {
            // Videos and podcasts play in their own apps.
            openURL(url)
        } else {
            lastRead = f
            openedAt = Date()
            reading = f
        }
    }

    private func finishReading() {
        if let f = lastRead, let start = openedAt {
            let seconds = Int(Date().timeIntervalSince(start))
            // A few seconds are just a glance.
            if seconds >= 5 { discover.markOpened(f, seconds: min(seconds, 3 * 3600)) }
        }
        lastRead = nil
        openedAt = nil
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DiscoverFilter.choices, id: \.self) { choice in
                    let on = choice == filter
                    Button { filter = choice } label: {
                        Text(choice.label).font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(Capsule().fill(on ? Color.accentColor : Color(.secondarySystemBackground)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if writer.mapsIdeas {
            ContentUnavailableView("Nothing found yet", systemImage: "sparkle.magnifyingglass",
                                   description: Text("Once a journal has given you a first idea, pieces by others, articles, news and videos that suit it arrive here."))
        } else if !cloud.syncs {
            SetUpFeed()
        } else {
            ContentUnavailableView("Nothing found yet", systemImage: "sparkle.magnifyingglass",
                                   description: Text("Every few hours, articles, news and videos from the outside world arrive here, the most important on top: what your ideas are missing, where they could go next, and good reasons to think again."))
        }
    }
}

struct FindCard: View {
    @EnvironmentObject private var discover: DiscoverStore
    @EnvironmentObject private var atlas: AtlasStore
    let find: Find
    let open: () -> Void
    let note: () -> Void
    @State private var reporting = false
    @State private var blocking = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(find.role.label, systemImage: find.role.symbol)
                .font(.caption.weight(.semibold)).foregroundStyle(find.role.color)
            Button(action: open) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(find.title).font(.system(.title3, design: .serif).weight(.semibold))
                        .foregroundStyle(discover.has(.opened, find.id) ? .secondary : .primary)
                    Text(find.details).font(.caption).foregroundStyle(.secondary)
                    if !find.gist.isEmpty { Text(find.gist).font(.subheadline).foregroundStyle(.primary) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            why
            if !find.question.isEmpty {
                Button { RecordRequest.shared.pending = true } label: {
                    Label { Text(find.question).italic().multilineTextAlignment(.leading) } icon: { Image(systemName: "mic") }
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Starts a journal recording")
            }
            actions
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color(.secondarySystemBackground)))
        .confirmationDialog("What is wrong with this piece?", isPresented: $reporting, titleVisibility: .visible) {
            ForEach(ReportReason.allCases) { reason in
                Button(reason.label) { run { try await discover.report(find, reason) } }
            }
        } message: { Text("It is hidden for you and reviewed.") }
        .confirmationDialog("Block \(find.author.isEmpty ? "this author" : find.author)?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) { run { try await discover.blockAuthor(find) } }
        } message: { Text("You will not see anything of theirs in Discover again.") }
        .alert("That did not go through", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { message = error.localizedDescription } }
    }

    private var why: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(find.pageIDs.compactMap { atlas.page($0) }) { page in
                NavigationLink { IdeaDetailView(pageID: page.id) } label: {
                    Label(page.title, systemImage: "lightbulb").font(.caption.weight(.medium)).multilineTextAlignment(.leading)
                }
            }
            if !find.why.isEmpty { Text(find.why).font(.subheadline) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(find.role.color.opacity(0.10)))
    }

    private var actions: some View {
        let kept = discover.has(.up, find.id)
        return HStack(spacing: 20) {
            Button { discover.toggle(.up, find) } label: { Image(systemName: kept ? "bookmark.fill" : "bookmark") }
                .accessibilityLabel(kept ? "Kept" : "Keep")
            Button { withAnimation { discover.toggle(.down, find) } } label: { Image(systemName: "hand.thumbsdown") }
                .accessibilityLabel("Not for me")
            Button(action: note) { Image(systemName: "text.bubble") }
                .accessibilityLabel("Say what you would rather see")
            if find.commonsID != nil {
                Menu {
                    Button { reporting = true } label: { Label("Report this piece", systemImage: "flag") }
                    Button(role: .destructive) { blocking = true } label: { Label("Block the author", systemImage: "person.slash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Report or block")
            }
            if let link = find.link { ShareLink(item: link) { Image(systemName: "square.and.arrow.up") } }
            Spacer()
            Button(find.format.verb, action: open).buttonStyle(.borderedProminent)
        }
        .buttonStyle(.borderless)
    }
}

extension FindRole {
    var color: Color {
        switch self {
        case .gap: return .teal
        case .extend: return .indigo
        case .challenge: return .orange
        }
    }
}

/// When the agent last looked, and every search it sent to the web.
struct DiscoverStatus: View {
    @EnvironmentObject private var discover: DiscoverStore

    var body: some View {
        if let run = discover.lastRun {
            VStack(alignment: .leading, spacing: 6) {
                Text("Last looked \(run.startedAt.formatted(.relative(presentation: .named)))").font(.footnote.weight(.semibold))
                if !run.summary.isEmpty { Text(run.summary).font(.footnote).foregroundStyle(.secondary) }
                if !run.searches.isEmpty {
                    // Every query, word for word, as it left.
                    DisclosureGroup("Searches sent to the web (\(run.searches.count))") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(run.searches, id: \.self) { Text("“\($0)”") }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    }
                    .font(.footnote)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

struct FindNoteSheet: View {
    @EnvironmentObject private var discover: DiscoverStore
    @Environment(\.dismiss) private var dismiss
    let find: Find
    @State private var text = ""
    @StateObject private var spoken = SpokenNote()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SpokenNoteField(prompt: "More like this, less of that, or what you already know", text: $text, spoken: spoken)
                } footer: {
                    Text(CloudSync.shared.phoneOnly ? "This is read before the next look." : "Your agent reads this before it looks again.")
                }
                let notes = discover.reactions(for: find.id).filter { $0.kind == .note }
                if !notes.isEmpty {
                    Section("Earlier notes") { ForEach(notes) { Text($0.note) } }
                }
            }
            .navigationTitle("Steer Discover")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { discover.addNote(text, find); dismiss() }
                        .disabled(spoken.phase != .idle || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .spokenNote(spoken, text: $text)
        .presentationDetents([.medium, .large])
    }
}

/// Everything opened from Discover, newest first, then what was read in its earlier version.
struct DiscoverHistoryView: View {
    @EnvironmentObject private var discover: DiscoverStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            if discover.opened.isEmpty && discover.earlierReading.isEmpty {
                ContentUnavailableView("Nothing opened yet", systemImage: "clock",
                                       description: Text("What you open from Discover is listed here."))
            }
            ForEach(discover.opened) { item in
                row(item.find.title, source: item.find.source, at: item.at, seconds: item.seconds, link: item.find.link)
            }
            if !discover.earlierReading.isEmpty {
                Section("From the earlier News tab") {
                    ForEach(discover.earlierReading) { r in
                        row(r.title, source: r.source, at: r.openedAt, seconds: r.seconds, link: URL(string: r.url))
                    }
                }
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, source: String, at: Date, seconds: Int, link: URL?) -> some View {
        Button { if let link { openURL(link) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.primary)
                Text([source, at.formatted(.relative(presentation: .named)), seconds >= 60 ? "\(seconds / 60) min" : ""]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

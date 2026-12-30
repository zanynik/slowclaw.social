import SafariServices
import SwiftUI

/// What the list shows: everything, one role, or what was liked.
enum DiscoverFilter: Hashable {
    case all, role(FindRole), kept

    static let choices: [DiscoverFilter] = [.all] + FindRole.allCases.map { .role($0) } + [.kept]

    var label: String {
        switch self {
        case .all: return "All"
        case .role(let r): return r.label
        case .kept: return "Liked"
        }
    }
}

/// A few things from the outside world, each chosen for one of your ideas. New ones first, then a clear end.
struct DiscoverView: View {
    @EnvironmentObject private var discover: DiscoverStore
    @EnvironmentObject private var cloud: CloudSync
    @ObservedObject private var writer = OpenWriter.shared
    @ObservedObject private var looker = OpenDiscover.shared
    @State private var filter: DiscoverFilter = .all
    @State private var reading: Find?
    @State private var openedAt: Date?
    @State private var lastRead: Find?
    @State private var noting: Find?
    @State private var answering: Find?
    @State private var recording = false
    /// The video that plays in its card; one at a time.
    @State private var playing: String?
    /// What was seen before this visit. It stays as it is during a visit.
    @State private var before: Set<String> = []
    @State private var beganAt = Date.distantPast
    @State private var showsEarlier = false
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
            CardScroll(commenting: $noting) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let s = looker.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
                    if discover.visible.isEmpty {
                        empty
                    } else {
                        chips
                        if filter == .kept {
                            if shown.isEmpty { Text("Nothing liked yet. Like a card to keep it here.").foregroundStyle(.secondary) }
                            ForEach(shown) { card($0) }
                        } else {
                            let parts = DiscoverStore.split(shown, before: before)
                            ForEach(parts.new) { card($0) }
                            CaughtUp(first: parts.new.isEmpty) { playing = nil; recording = true }
                            if !parts.earlier.isEmpty {
                                Button { withAnimation { showsEarlier.toggle() } } label: {
                                    Label(showsEarlier ? "Hide earlier cards" : "Show earlier cards (\(parts.earlier.count))",
                                          systemImage: showsEarlier ? "chevron.up" : "chevron.down")
                                        .frame(maxWidth: .infinity)
                                }
                                .font(.subheadline)
                                if showsEarlier { ForEach(parts.earlier) { card($0) } }
                            }
                        }
                    }
                    DiscoverStatus()
                }
                .padding()
            } panel: { FindComments(find: $0) }
            .navigationTitle("Discover")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { DiscoverHistoryView() } label: { Image(systemName: "clock.arrow.circlepath") }
                        .accessibilityLabel("History")
                }
            }
            .refreshable { await cloud.sync(); writer.kick(); begin() }
            .alert("Done", isPresented: Binding(get: { discover.confirmed != nil }, set: { if !$0 { discover.confirmed = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(discover.confirmed ?? "") }
            .safeAreaInset(edge: .bottom) { if let f = discover.justPutAway { HiddenNote(find: f).id(f.id) } }
            .sheet(item: $reading, onDismiss: finishReading) { f in
                if let url = f.link { SafariView(url: url).ignoresSafeArea() }
            }
            .fullScreenCover(item: $answering) { RecordView(about: JournalContext($0)) }
            .background { Color.clear.fullScreenCover(isPresented: $recording) { RecordView() } }
        }
        .onAppear { if Date().timeIntervalSince(beganAt) > 300 { begin() } }
        .onDisappear { playing = nil }
    }

    private func begin() {
        before = discover.seenOrOpened
        beganAt = Date()
        showsEarlier = false
    }

    private func card(_ f: Find) -> some View {
        FindCard(find: f, playing: playing == f.id, play: { play(f) }, open: { open(f) }, note: { noting = f },
                 answer: { playing = nil; answering = f })
            .onScrollVisibilityChange(threshold: 0.5) { if $0 { discover.markSeen(f.id) } }
    }

    private func play(_ f: Find) {
        discover.markOpened(f)
        playing = f.id
    }

    private func open(_ f: Find) {
        guard let url = f.link else { return }
        discover.markOpened(f)
        playing = nil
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

/// The end of what is new. Discover does not go on forever: the next good thing is a thought of your own.
struct CaughtUp: View {
    /// Nothing was new, so this stands at the top.
    let first: Bool
    let record: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text("You're caught up").font(.headline)
            Text(first ? "Nothing new since your last visit. What is on your mind?" : "That was everything new. What stayed with you?")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action: record) { Label("Record a journal", systemImage: "mic") }.buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

/// Offers for a few seconds to take a thumbs-down back.
struct HiddenNote: View {
    @EnvironmentObject private var discover: DiscoverStore
    let find: Find

    var body: some View {
        AwayNote(text: "Hidden. You will get less like this.", reasons: ["Not my subject", "Too basic", "Knew it already"],
                 undo: { discover.toggle(.down, find) }, pick: { discover.sayWhy($0, find) },
                 done: { if discover.justPutAway?.id == find.id { discover.justPutAway = nil } })
    }
}

/// One find, built like a card in the Feed (`BlockCard`): where it belongs, the picture, a few words, and one row of buttons.
struct FindCard: View {
    @EnvironmentObject private var discover: DiscoverStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var works: WorksStore
    let find: Find
    let playing: Bool
    let play: () -> Void
    let open: () -> Void
    let note: () -> Void
    let answer: () -> Void
    @State private var showsAll = false
    @State private var justLiked = false
    @State private var reporting = false
    @State private var blocking = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                topLine
                if let source { Text(source.label).font(.caption2.weight(.semibold)).foregroundStyle(source.colour) }
            }
            VStack(alignment: .leading, spacing: 8) {
                picture
                words
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { like() }
            .overlay {
                if justLiked {
                    Image(systemName: "heart.fill").font(.system(size: 64)).foregroundStyle(.white).shadow(radius: 8)
                        .transition(.scale.combined(with: .opacity)).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            sourceLine
            if !find.question.isEmpty {
                Button(action: answer) { Text(find.question).italic().font(.subheadline).multilineTextAlignment(.leading) }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Starts a journal recording that answers this")
            }
            if let reply = store.replies(to: find.id).first {
                NavigationLink { JournalDetailView(journalID: reply.id) } label: {
                    Label("You replied: \(reply.displayTitle)", systemImage: "arrowshape.turn.up.left").font(.caption).lineLimit(1)
                }
            }
            actions
        }
        .padding(14)
        .background(source.map { AnyShapeStyle($0.colour.opacity(0.14)) } ?? AnyShapeStyle(.background.secondary), in: RoundedRectangle(cornerRadius: 14))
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

    /// Who chose it, while there are two makers, in the colours of the Feed.
    private var source: PieceSource? { discover.hasTwoMakers ? find.isOpen ? .open : .claude : nil }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { message = error.localizedDescription } }
    }

    private func like() {
        discover.like(find)
        withAnimation(.spring(duration: 0.25)) { justLiked = true }
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            withAnimation { justLiked = false }
        }
    }

    /// "Fill a gap · A table on the street", which opens the idea.
    @ViewBuilder private var topLine: some View {
        let label = HStack(spacing: 5) {
            Image(systemName: find.isSurprise ? "sparkles" : find.role.symbol)
            Text(find.isSurprise ? "Today's surprise" : find.role.label)
        }
        .font(.caption.weight(.semibold)).foregroundStyle(find.colour)
        if let idea = find.pageIDs.lazy.compactMap({ atlas.page($0) }).first {
            NavigationLink { IdeaDetailView(pageID: idea.id) } label: {
                HStack(spacing: 6) {
                    label
                    Text("· " + idea.title).font(.caption).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        } else if find.isSurprise {
            HStack(spacing: 6) { label; Text("· outside your usual subjects").font(.caption).foregroundStyle(.secondary) }
        } else { label }
    }

    @ViewBuilder private var picture: some View {
        if let video = find.youTubeID {
            if playing {
                YouTubePlayer(id: video, start: find.startsAt ?? 0).aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Button(action: play) { VideoStill(id: video, start: find.startsAt) }
                    .buttonStyle(.plain).accessibilityLabel("Play \(find.title)")
            }
        } else if find.drawing.isSlideshow {
            SlidesView(block: find.drawing)
        } else if let svg = find.svg {
            Group {
                if let image = works.image(for: find.drawing) { Image(uiImage: image).resizable().scaledToFit() }
                else { Rectangle().fill(.quaternary).aspectRatio(SVGCheck.aspect(svg), contentMode: .fit).overlay { ProgressView() } }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .ignore).accessibilityLabel(SVGCheck.words(svg)).accessibilityAddTraits(.isImage)
            .task(id: find.updatedAt) { await works.drawPicture(find.drawing) }
        } else {
            // Nothing was drawn for it: its own words are the picture.
            Text(find.headline).font(.system(.title2, design: .serif).weight(.semibold)).foregroundStyle(.white)
                .minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                .padding(20).frame(maxWidth: .infinity, minHeight: 170, alignment: .bottomLeading)
                .background(alignment: .topTrailing) {
                    Image(systemName: find.role.symbol).font(.system(size: 88)).foregroundStyle(.white.opacity(0.16)).padding(14).accessibilityHidden(true)
                }
                .background(LinearGradient(colors: [find.colour.mix(with: .black, by: 0.25), find.colour.mix(with: .black, by: 0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var isPlain: Bool { find.youTubeID == nil && find.svg == nil }

    /// The hook, three lines of what it says, and after "more" the rest with why it is here.
    @ViewBuilder private var words: some View {
        if !isPlain { Text(find.headline).font(.headline) }
        let cut = !showsAll && (!find.why.isEmpty || BlockCard.isLong(find.gist))
        if !find.gist.isEmpty { Text(find.gist).lineLimit(cut ? 3 : nil) }
        if cut {
            Button("more") { withAnimation { showsAll = true } }
                .buttonStyle(.borderless).font(.callout).foregroundStyle(.secondary)
                .accessibilityLabel("Show the whole text")
        } else if !find.why.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Why it is here").font(.caption.weight(.semibold)).foregroundStyle(find.colour)
                Text(find.why).font(.subheadline)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(find.colour.opacity(0.10)))
        }
    }

    /// The original: its title when the hook stands above, where it is from, and how long it takes.
    private var sourceLine: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    if find.headline != find.title { Text(find.title).font(.footnote.weight(.medium)).foregroundStyle(.primary) }
                    Text(find.details).font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Label(find.format.verb, systemImage: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the original")
    }

    /// The same row as under a card in the Feed (`ReactionBar`), with Reply in the place of Publish.
    private var actions: some View {
        let liked = discover.has(.up, find.id)
        return HStack(spacing: 18) {
            Button { discover.toggle(.up, find) } label: { LikeIcon(on: liked) }
                .accessibilityLabel("Like").accessibilityHint("More like this")
            // The card is hidden with this.
            Button { withAnimation { discover.toggle(.down, find) } } label: { Image(systemName: "hand.thumbsdown") }
                .accessibilityLabel("Dislike")
            Button(action: note) { Image(systemName: "text.bubble") }.accessibilityLabel("Comment")
            if let link = find.link {
                ShareLink(item: link, subject: Text(find.title)) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share")
            }
            if find.commonsID != nil {
                Menu {
                    Button { reporting = true } label: { Label("Report this piece", systemImage: "flag") }
                    Button(role: .destructive) { blocking = true } label: { Label("Block the author", systemImage: "person.slash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Report or block")
            }
            Spacer(minLength: 0)
            Button(action: answer) { Label("Reply", systemImage: "mic") }.buttonStyle(.borderedProminent)
                .accessibilityHint("Records a journal entry about this")
        }
        .buttonStyle(.borderless)
        .font(.body)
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

extension Find {
    var colour: Color { isSurprise ? .pink : role.color }
}

/// When the agent last looked, and every search it sent to the web.
struct DiscoverStatus: View {
    @EnvironmentObject private var discover: DiscoverStore

    var body: some View {
        ForEach(discover.lastRuns) { run in
            VStack(alignment: .leading, spacing: 6) {
                Text("\(discover.hasTwoMakers ? (run.isOpen ? "Open model: last" : "Claude: last") : "Last") looked \(run.startedAt.formatted(.relative(presentation: .named)))").font(.footnote.weight(.semibold))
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

struct FindComments: View {
    @EnvironmentObject private var discover: DiscoverStore
    let find: Find

    var body: some View {
        CommentPanel(prompt: "More like this, less of that?",
                     hint: find.isOpen || CloudSync.shared.phoneOnly ? "This is read before the next look." : "Your agent reads this before it looks again.",
                     earlier: discover.reactions(for: find.id).filter { $0.kind == .note }.map(\.note)) { discover.addNote($0, find) }
    }
}

/// Everything opened from Discover, newest first, then what was read in its earlier version.
struct DislikedFindsView: View {
    @EnvironmentObject private var discover: DiscoverStore

    var body: some View {
        List {
            ForEach(discover.disliked, id: \.find.id) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.find.headline)
                        Text([item.find.source, item.why].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Bring back") { withAnimation { discover.toggle(.down, item.find) } }.buttonStyle(.bordered).font(.footnote)
                }
            }
        }
        .overlay { if discover.disliked.isEmpty { ContentUnavailableView("Nothing disliked", systemImage: "hand.thumbsdown") } }
        .navigationTitle("Disliked")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// What was opened, and the way to what was disliked.
struct DiscoverHistoryView: View {
    @EnvironmentObject private var discover: DiscoverStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            let disliked = discover.disliked.count
            if disliked > 0 {
                NavigationLink { DislikedFindsView() } label: { Label("Disliked (\(disliked))", systemImage: "hand.thumbsdown") }
            }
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

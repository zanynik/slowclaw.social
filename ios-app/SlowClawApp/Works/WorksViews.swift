import SwiftUI

/// What journaling has produced: the latest blocks of every work, newest first.
struct FeedView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var cloud: CloudSync
    @ObservedObject private var writer = OpenWriter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                let feed = works.feed
                if feed.isEmpty {
                    ScrollView {
                        VStack(spacing: 14) {
                            OpenStatus()
                            if cloud.syncs || writer.mapsIdeas {
                                ContentUnavailableView {
                                    Label(works.cards.isEmpty ? "Nothing made yet" : "Nothing new", systemImage: "sparkles")
                                } description: {
                                    Text(works.cards.isEmpty ? "Keep journaling. When your journal turns into something real, like a scene, a passage or a picture, it appears here, ready to share."
                                         : "What you published or disliked is in Projects. Keep journaling, and the next piece appears here.")
                                }
                            } else {
                                SetUpFeed()
                            }
                        }
                        .padding()
                    }
                } else {
                    BlockScroll {
                        LazyVStack(spacing: 14) {
                            if !writer.mapsIdeas { AgentStatus() }
                            OpenStatus()
                            ForEach(feed) { b in
                                if works.hasLeft(b) { PublishedLine(block: b) } else { BlockCard(block: b, inFeed: true) }
                            }
                        }
                        .padding()
                        .animation(.default, value: works.justPublished)
                    }
                }
            }
            .navigationTitle("Feed")
            .refreshable { await cloud.sync(); writer.kick() }
            .safeAreaInset(edge: .bottom) { if let b = works.justPutAway { PutAwayNote(block: b).id(b.id) } }
        }
        .onAppear { works.clearPublished(); DailyNote.shared.feedIsOpen = true }
        .onChange(of: scenePhase) { _, phase in if phase == .background { works.clearPublished() } }
        .onDisappear { works.markLooked(); DailyNote.shared.feedIsOpen = false }
        // The new book, right after the tap that made it.
        .sheet(item: $works.justMade) { w in
            NavigationStack {
                WorkView(workID: w.id)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { works.justMade = nil } } }
            }
        }
    }
}

/// Offers for a few seconds to take a thumbs-down back.
struct PutAwayNote: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block

    var body: some View {
        AwayNote(text: "Out of your Feed. It is in Projects, under Disliked.", reasons: ["Not my voice", "Boring", "Wrong idea"],
                 undo: { works.toggleThumb(.down, block: block) }, pick: { works.sayWhy($0, block: block) },
                 done: { if works.justPutAway?.id == block.id { works.justPutAway = nil } })
    }
}

/// For a few seconds after a dislike, in the Feed and in Discover: Undo, and one tap to say why.
struct AwayNote: View {
    let text: String
    let reasons: [String]
    let undo: () -> Void
    let pick: (String) -> Void
    let done: () -> Void
    @State private var picked: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(picked.map { "Noted: \($0.prefix(1).lowercased() + $0.dropFirst())." } ?? text).font(.footnote)
                Spacer()
                Button("Undo") { withAnimation { undo() } }.font(.footnote.weight(.semibold))
            }
            if picked == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(reasons, id: \.self) { reason in
                            Button(reason) { pick(reason); withAnimation { picked = reason } }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule).font(.footnote)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal).padding(.bottom, 8)
        .task(id: picked) {
            try? await Task.sleep(for: .seconds(picked == nil ? 8 : 2))
            if !Task.isCancelled { withAnimation { done() } }
        }
    }
}

/// The heart, the same in the Feed and in Discover.
struct LikeIcon: View {
    let on: Bool
    var body: some View { Image(systemName: on ? "heart.fill" : "heart").foregroundStyle(on ? AnyShapeStyle(.red) : AnyShapeStyle(.tint)) }
}

/// What is left of a card after Publish, until the Feed is opened again.
struct PublishedLine: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block

    var body: some View {
        let state = works.publishState(block)
        NavigationLink { WorkView(workID: block.homeID, focus: block.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: state == .queued || state == .updating ? "clock" : "checkmark.circle.fill").foregroundStyle(.green)
                Text(state == .queued ? "Publishing soon" : state == .updating ? "The update goes out soon" : "Published").foregroundStyle(.primary)
                Text("· See it in Projects").foregroundStyle(Color.accentColor)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

extension EnvironmentValues {
    /// The piece whose comments are open, set by the button under a card and shown by the `BlockScroll` around it.
    @Entry var commenting: Binding<Block?> = .constant(nil)
}

/// Every list of cards is in one of these, because it opens the comments.
struct BlockScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var commenting: Block?

    var body: some View {
        CardScroll(commenting: $commenting, content: content) { BlockComments(block: $0) }
            .environment(\.commenting, $commenting)
    }
}

/// One line: when the works agent last ran.
struct AgentStatus: View {
    @EnvironmentObject private var works: WorksStore

    var body: some View {
        if let run = works.lastRun {
            Text("Updated \((run.finishedAt ?? run.startedAt).formatted(.relative(presentation: .named)))")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Projects (shown in the Projects tab)

extension Work {
    var symbol: String {
        switch kind {
        case "script": return "film"
        case "book": return "book.closed"
        case "essay": return "doc.richtext"
        case "email": return "envelope"
        case "post": return "text.bubble"
        case "card": return "quote.bubble"
        case "video": return "play.rectangle"
        case "game": return "gamecontroller"
        default: return "doc.text"
        }
    }

    /// What one piece of it is called.
    var part: String {
        switch kind {
        case "script": return "scene"
        case "book": return "chapter"
        case "essay": return "essay"
        default: return "part"
        }
    }
}

/// The collections as covers. Each opens the whole.
struct CollectionsGrid: View {
    @EnvironmentObject private var works: WorksStore
    let list: [Work]
    let filter: PieceFilter
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 16)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(list) { w in
                NavigationLink { WorkView(workID: w.id, filter: filter) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        CoverView(work: w)
                        Text("\(filter.count(works.blocks(in: w.id, filter).count, w.part)) · \(Self.when(works.lastActivity(w)))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// "today", "yesterday", or a short date.
    static func when(_ d: Date) -> String {
        if Calendar.current.isDateInToday(d) { return "today" }
        if Calendar.current.isDateInYesterday(d) { return "yesterday" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// The single pieces of one kind, such as all quote cards.
struct SinglesView: View {
    @EnvironmentObject private var works: WorksStore
    let kind: String
    @State var filter: PieceFilter

    static func name(_ kind: String) -> String {
        switch kind {
        case "card": return "Cards and picture stories"
        case "post": return "Short posts"
        case "video": return "Clips"
        default: return "Pieces"
        }
    }
    static func symbol(_ kind: String) -> String {
        switch kind {
        case "card": return "quote.bubble"
        case "post": return "text.bubble"
        case "video": return "play.rectangle"
        default: return "doc.text"
        }
    }

    var body: some View {
        let list = works.singles(filter).first { $0.kind == kind }?.pieces ?? []
        BlockScroll {
            LazyVStack(spacing: 14) {
                FilterPicker(filter: $filter)
                if list.isEmpty { NothingFiltered(filter: filter) }
                ForEach(list) { BlockCard(block: $0, inFeed: true) }
            }
            .padding()
        }
        .navigationTitle(Self.name(kind))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One block, built the same for every kind: where it comes from, the picture, the words, and one row of buttons.
struct BlockCard: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var store: Store
    @ObservedObject private var writer = OpenWriter.shared
    let block: Block
    var inFeed = false
    @State private var showsAll = false
    @State private var justLiked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inFeed, block.isBookIdea {
                Text("Book idea").font(.caption).foregroundStyle(.secondary)
            } else if inFeed, let w = works.work(block.homeID) {
                NavigationLink { WorkView(workID: w.id, focus: block.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(topLine(w)).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if block.isRenewed { Text("Updated").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor) }
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            piece
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { like() }
                .overlay {
                    if justLiked {
                        Image(systemName: "heart.fill").font(.system(size: 64)).foregroundStyle(.white).shadow(radius: 8)
                            .transition(.scale.combined(with: .opacity)).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            if writer.rewriting.contains(block.id) {
                HStack(spacing: 8) { ProgressView(); Text("Changing it…").font(.footnote).foregroundStyle(.secondary) }
            }
            PublishNotice(block: block)
            ReactionBar(block: block)
        }
        .padding(inFeed ? 14 : 0)
        .background(inFeed ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension BlockCard {
    private var isCard: Bool { works.isCard(block) }
    /// Three lines are enough to decide whether to read on.
    private var isCut: Bool { inFeed && !showsAll && Self.isLong(block.body) }
    static func isLong(_ text: String) -> Bool { text.count > 140 || text.filter(\.isNewline).count > 2 }

    /// "Zero Profit · Chapter 3 · from your journal on 23 December"
    private func topLine(_ w: Work) -> String {
        // Single pieces lie in one big work for each kind, whose name says nothing new.
        let place = works.placement(of: block)
        let entries = block.journalIDs.compactMap { store.journal($0) }.filter { !$0.deleted }
        var from: String?
        if entries.count == 1, let at = entries.first?.createdAt {
            let thisYear = Calendar.current.isDate(at, equalTo: Date(), toGranularity: .year)
            from = "from your journal on " + at.formatted(thisYear ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
        } else if entries.count > 1 { from = "from \(entries.count) journal entries" }
        return [place?.work.title, place?.part ?? block.label(workKind: w.kind), from].compactMap { $0 }.joined(separator: " · ")
    }

    private func like() {
        works.like(block)
        withAnimation(.spring(duration: 0.25)) { justLiked = true }
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            withAnimation { justLiked = false }
        }
    }

    /// The picture first, then the words. A quote card says it all in its picture.
    @ViewBuilder private var piece: some View {
        let changes = works.changes(of: block)
        // In the Feed only what is new, until the whole piece is asked for.
        let onlyNew = inFeed && !showsAll && !isCard && changes.map { $0.hasNew && !$0.isRewrite } == true
        VStack(alignment: .leading, spacing: 8) {
            if block.isBookIdea {
                BookIdeaView(block: block)
            } else if onlyNew, block.clip == nil, block.video == nil {
                EmptyView()
            } else if block.clip != nil {
                VoiceClipView(block: block)
            } else if let video = block.video {
                ClipView(path: video) { picture }
            } else if block.isSlideshow {
                SlidesView(block: block)
                SlidesVideoButton(block: block)
            } else if works.hasPicture(block) {
                picture
            }
            if !block.title.isEmpty, !isCard, !block.isBookIdea { Text(block.title).font(.headline) }
            if let changes { ChangesHeader(block: block, changes: changes) }
            if let changes, isCard { Text("Before: “\(changes.before)”").font(.callout).foregroundStyle(.secondary) }
            if let changes, onlyNew {
                Text(changes.onlyNew)
                    .font(works.work(block.workID)?.kind == "script" ? .system(.callout, design: .monospaced) : .body)
                    .lineLimit(14).textSelection(.enabled)
                Button("See the whole piece") { withAnimation { showsAll = true } }
                    .buttonStyle(.borderless).font(.callout).foregroundStyle(.secondary)
            } else if !block.body.isEmpty, !isCard, !block.isBookIdea {
                Text(changes?.whole ?? AttributedString(block.body))
                    .font(works.work(block.workID)?.kind == "script" && !block.isProposal ? .system(.callout, design: .monospaced) : .body)
                    .lineLimit(isCut ? 3 : nil)
                    .textSelection(.enabled)
                if isCut {
                    Button("more") { withAnimation { showsAll = true } }
                        .buttonStyle(.borderless).font(.callout).foregroundStyle(.secondary)
                        .accessibilityLabel("Show the whole text")
                }
            }
            if !block.caption.isEmpty, !isCard, !isCut || block.isProposal, !onlyNew {
                Text(block.caption).font(.caption).foregroundStyle(.secondary).italic()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The block's picture, or a grey frame while it is drawn (or when a video has no picture).
    fileprivate var picture: some View {
        Group {
            if let img = works.image(for: block) {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                    .aspectRatio(block.svg.map { SVGCheck.aspect($0) } ?? 16 / 9, contentMode: .fit)
                    .overlay { if works.hasPicture(block) { ProgressView() } }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel(isCard ? block.body : block.caption.isEmpty ? block.title : block.caption)
        .task(id: block.updatedAt) { await works.drawPicture(block) }
    }
}

private struct SharedClip: Identifiable { let url: URL; var id: URL { url } }

/// The system's share sheet, for a file that was not there yet when Share was tapped.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Makes a picture story into a video, for apps that want one. Only when it is asked for, because it takes a moment.
private struct SlidesVideoButton: View {
    @ObservedObject private var voiceClips = VoiceClipStore.shared
    let block: Block
    @State private var video: SharedClip?
    @State private var problem: String?

    var body: some View {
        Button {
            Task {
                do { video = SharedClip(url: try await voiceClips.film(slideshow: block)) } catch is CancellationError {} catch {
                    problem = UIApplication.shared.applicationState == .active ? error.localizedDescription : "Keep SlowClaw open while the video is made."
                }
            }
        } label: {
            if let part = voiceClips.filming[block.id] {
                HStack(spacing: 8) { ProgressView(); Text("Making the video… \(Int(part * 100)) %").monospacedDigit() }
            } else { Label("Make video", systemImage: "film") }
        }
        .buttonStyle(.bordered).font(.callout)
        .disabled(voiceClips.filming[block.id] != nil)
        .accessibilityHint("Makes a video of the pictures with music, to share or save")
        .sheet(item: $video) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .alert("No video", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
    }
}

/// The same row under every card, whatever it is: like, dislike, comment, share, and on the right the one step
/// that is left to the owner. That is Publish, or for an idea for a clip or a book, having it made.
struct ReactionBar: View {
    @EnvironmentObject private var works: WorksStore
    @ObservedObject private var clips = ClipStore.shared
    @ObservedObject private var voiceClips = VoiceClipStore.shared
    @ObservedObject private var queue = PublishQueue.shared
    @Environment(\.openURL) private var openURL
    let block: Block
    @Environment(\.commenting) private var commenting
    @State private var confirmPublish = false
    @State private var confirmWithdraw = false
    @State private var problem: String?
    @State private var publishingOpen = false
    /// A clip that was shared before its video was made.
    @State private var makingToShare = false
    @State private var clipToShare: SharedClip?
    @State private var shareProblem: String?

    var body: some View {
        let thumb = works.thumb(on: block)
        HStack(spacing: 18) {
            Button { works.toggleThumb(.up, block: block) } label: {
                LikeIcon(on: thumb == .up)
            }
            .accessibilityLabel("Like").accessibilityHint("More like this")
            // The piece leaves the Feed with this.
            Button { withAnimation { works.toggleThumb(.down, block: block) } } label: {
                Image(systemName: thumb == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            }
            .accessibilityLabel("Dislike")
            Button { commenting.wrappedValue = block } label: { Image(systemName: "text.bubble") }
                .accessibilityLabel("Comment")
            if block.action == .send, let url = mailURL {
                Menu {
                    Button { openURL(url) } label: { Label("Send as email", systemImage: "envelope") }
                    share { Label("Share", systemImage: "square.and.arrow.up") }
                } label: { shareIcon }
                .accessibilityLabel("Share")
            } else {
                share { shareIcon }.accessibilityLabel("Share")
            }
            Spacer(minLength: 0)
            Group { if block.isBookIdea { MakeBookButton(block: block) } else if block.isProposal { film } else { publish } }
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .buttonStyle(.borderless)
        .font(.body)
        .sheet(isPresented: $publishingOpen) { PublishSheet(block: block) }
        .sheet(item: $clipToShare) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]) }
        .confirmationDialog("Publish \"\(block.title.isEmpty ? "this" : block.title)\"\(block.isPublished ? " again, as it is now" : "")?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button(block.isPublished ? "Update" : "Publish") {
                if block.clip == nil { works.approve(block) } else { voiceClips.publish(block) }
            }
        } message: {
            Text(block.clip != nil && block.clip?.spoken == nil
                ? "This clip, with your voice, is uploaded now. It goes to the commons on slowclaw.social, where anyone can play it, on the next run of your works agent. The rest of the recording stays on this iPhone."
                : block.isPublished
                ? "It was improved since you published it. On the next run of your works agent, this version takes the place of the public one."
                : (works.work(block.workID)?.kind == "email" ? "This was written as a letter to someone. " : "")
                    + "It goes to the commons on slowclaw.social, where anyone can read it, on the next run of your works agent. "
                    + (works.placement(of: block).map { "It appears there as part of \"\($0.work.title)\", with its title, description and cover. " } ?? "") + "Your journal stays private.")
        }
        .confirmationDialog("Take this out of the commons?", isPresented: $confirmWithdraw, titleVisibility: .visible) {
            Button("Take it out", role: .destructive) {
                Task {
                    do { try await works.withdraw(block) } catch { problem = error.localizedDescription }
                }
            }
        } message: {
            Text("Its page goes away within a few hours. Copies elsewhere, such as your own website, stay.")
        }
        .alert("Could not publish", isPresented: Binding(
            get: { voiceClips.publishProblem?.block == block.id }, set: { if !$0 { voiceClips.publishProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(voiceClips.publishProblem?.message ?? "") }
        .alert("Could not make the video", isPresented: Binding(get: { shareProblem != nil }, set: { if !$0 { shareProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(shareProblem ?? "") }
        .alert("Could not take it out", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    /// Nothing is made of a clip idea until the owner asks for it.
    @ViewBuilder private var film: some View {
        if works.filmAsked(block.id) {
            Menu {
                Section("It is made on the next run of your works agent.") {
                    Button { works.toggleFilm(block) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                }
            } label: { Label("Making it soon", systemImage: "clock") }
            .font(.callout)
        } else {
            Button { works.toggleFilm(block) } label: { Label("Make clip", systemImage: "film") }
                .buttonStyle(.borderedProminent)
        }
    }

    /// The one step that makes something public.
    @ViewBuilder private var publish: some View {
        let state = works.publishState(block)
        if let job = queue.job(for: block) {
            // Why it stopped, and what to do, stands above the buttons (`PublishNotice`).
            if job.stop == nil {
                Menu {
                    Section(queue.online ? "It is checked first, then it goes out." : "It goes out when this iPhone is online again.") {
                        Button(role: .destructive) { queue.takeBack(block.id) } label: { Label(block.isPublished ? "Don't update" : "Don't publish", systemImage: "xmark") }
                    }
                } label: { Label(queue.online ? "Publishing…" : "Waiting for internet", systemImage: "clock") }
                .font(.callout)
            }
        } else if voiceClips.publishing.contains(block.id) {
            ProgressView()
        } else if block.isPublished {
            published(state)
        } else if state == .queued, voiceClips.isUploaded(block) {
            Label("Publishing soon", systemImage: "clock").foregroundStyle(.secondary).font(.callout)
        } else {
            Button { askToPublish() } label: { Label("Publish", systemImage: "globe") }
                .buttonStyle(.borderedProminent)
                .disabled(block.clip != nil && !voiceClips.isPlayable(block))
        }
    }

    /// It goes out right after the tap when the open model can read it first. Else the works agent sends it out on its next run,
    /// and the phone asks each time.
    private func askToPublish() {
        if !PublishSheet.fits(block) { confirmPublish = true } else if PublishSheet.asks(block) { publishingOpen = true } else { queue.publish(block) }
    }

    @ViewBuilder private func published(_ state: PublishState) -> some View {
        // The works agent makes a changed clip a new one, which the phone has to upload first.
        let improved = state == .improved && (block.clip == nil || block.isOpen)
        if block.commonsURL != nil || block.safeDoneURL != nil {
            Menu {
                if state == .updating { Text("The update goes out soon") }
                if let url = block.commonsURL { Link(destination: url) { Label("Open in the commons", systemImage: "globe") } }
                if let own = block.safeDoneURL { Link(destination: own) { Label("Open on \(own.host() ?? "the web")", systemImage: "safari") } }
                if block.commonsURL != nil {
                    Button(role: .destructive) { confirmWithdraw = true } label: { Label("Take out of the commons", systemImage: "minus.circle") }
                }
            } label: {
                if improved { Image(systemName: "ellipsis.circle").accessibilityLabel("Where it is published") }
                else if state == .updating { Label("Updating soon", systemImage: "clock") }
                else { Label("Published", systemImage: "checkmark.circle") }
            }
        } else if !improved {
            Label("Published", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
        if improved {
            Button { askToPublish() } label: { Label("Update", systemImage: "arrow.up.circle") }.buttonStyle(.borderedProminent)
        }
    }

    /// The clip can be played before its video is made, but only the video can be shared.
    private func shareWhenMade() {
        makingToShare = true
        Task {
            do { clipToShare = SharedClip(url: try await voiceClips.finished(block).video) } catch { shareProblem = error.localizedDescription }
            makingToShare = false
        }
    }

    private var shareIcon: some View { Image(systemName: "square.and.arrow.up") }

    @ViewBuilder private func share<L: View>(@ViewBuilder label: () -> L) -> some View {
        // A post goes out as it is written; its title is only a label here.
        let isPost = works.work(block.workID)?.kind == "post"
        let text = isPost && !block.body.isEmpty ? block.body : [block.title, block.body].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let files = voiceClips.files(for: block) {
            ShareLink(item: files.video, subject: Text(block.title)) { label() }
        } else if block.clip != nil {
            Button { shareWhenMade() } label: { if makingToShare { ProgressView() } else { label() } }
                .disabled(makingToShare || !voiceClips.isPlayable(block))
        } else if let file = block.video.flatMap({ clips.files[$0] }) {
            // Once the film has been played it is on the phone, so share the film itself.
            ShareLink(item: file, subject: Text(block.title), message: Text(block.title)) { label() }
        } else if block.isSlideshow {
            let slides = SlideFile.all(of: block)
            ShareLink(items: slides, subject: Text(block.title), message: works.isCard(block) ? nil : Text(block.title),
                      preview: { SharePreview("\(block.title.isEmpty ? "Slide" : block.title), \($0.number) of \(slides.count)") }) { label() }
        } else if let img = works.image(for: block) {
            let picture = Image(uiImage: img)
            let words = isPost ? text : block.caption.isEmpty ? block.title : block.caption
            ShareLink(item: picture, subject: Text(block.title), message: works.isCard(block) ? nil : Text(words),
                      preview: SharePreview(block.title.isEmpty ? "Picture" : block.title, image: picture)) { label() }
        } else {
            ShareLink(item: text, subject: Text(block.title)) { label() }
        }
    }

    /// Your own mail app sends it: the agent never can.
    private var mailURL: URL? {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = block.actionTo.trimmingCharacters(in: .whitespaces)
        c.queryItems = [URLQueryItem(name: "subject", value: block.title), URLQueryItem(name: "body", value: block.body)]
        return c.url
    }
}

struct BlockComments: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block

    var body: some View {
        CommentPanel(prompt: "What should change?",
                     hint: block.isOpen ? "The open model changes it now, on this iPhone. Your comment stays here." : "Your works agent changes it on its next run.",
                     earlier: works.reactions(for: block.id).filter { $0.kind == .note }.map(\.note)) { works.addNote($0, block: block) }
    }
}

/// A whole work, block by block.
struct WorkView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
    let workID: String
    var focus: String?
    @State var filter = PieceFilter.all
    @State private var versionsOf: Block?
    @State private var editing = false

    var body: some View {
        ScrollViewReader { proxy in
            BlockScroll {
                VStack(alignment: .leading, spacing: 22) {
                    if let w = works.work(workID) {
                        VStack(alignment: .leading, spacing: 6) {
                            if w.isCollection { CoverView(work: w).frame(width: 150).padding(.bottom, 8) }
                            Text(w.title).font(.title2.bold())
                            if !w.summary.isEmpty { Text(w.summary).foregroundStyle(.secondary) }
                            if let idea = atlas.page(w.pageID) {
                                NavigationLink { IdeaDetailView(pageID: idea.id) } label: {
                                    Label(idea.title, systemImage: "point.3.connected.trianglepath.dotted").font(.caption)
                                }
                            }
                            if let s = w.publishedURL, s.lowercased().hasPrefix("https://"), let url = URL(string: s) {
                                Link(destination: url) { Label("Published version", systemImage: "globe").font(.caption) }
                            }
                            if let gaps = w.gaps, !gaps.isEmpty { StillMissing(text: gaps).padding(.top, 4) }
                        }
                    }
                    let all = works.blocks(in: workID)
                    let shown = all.filter(filter.shows)
                    if filter != .all || (all.contains(where: \.isPublished) && !all.allSatisfy(\.isPublished)) { FilterPicker(filter: $filter) }
                    if shown.isEmpty, !all.isEmpty { NothingFiltered(filter: filter) }
                    ForEach(shown) { b in
                        VStack(alignment: .leading, spacing: 6) {
                            BlockCard(block: b)
                            HStack(spacing: 14) {
                                if !b.history.isEmpty {
                                    Button { versionsOf = b } label: {
                                        Label("\(b.history.count + 1) versions", systemImage: "clock.arrow.circlepath")
                                    }
                                }
                                ForEach(b.journalIDs.compactMap { store.journal($0) }.filter { !$0.deleted }.prefix(3)) { j in
                                    NavigationLink { JournalDetailView(journalID: j.id) } label: {
                                        Label(j.createdAt.dayLabel, systemImage: "book.closed")
                                    }
                                }
                            }
                            .font(.caption).buttonStyle(.borderless)
                            Divider()
                        }
                        .id(b.id)
                    }
                }
                .padding()
            }
            .onAppear {
                if let focus { DispatchQueue.main.async { proxy.scrollTo(focus, anchor: .top) } }
            }
        }
        .navigationTitle(works.work(workID)?.title ?? "Work")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if works.work(workID)?.isCollection == true {
                ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
            }
        }
        .sheet(isPresented: $editing) { BookSheet(workID: workID) }
        .sheet(item: $versionsOf) { b in VersionsView(block: b) }
    }
}

/// Earlier versions of one block, newest first.
struct VersionsView: View {
    @Environment(\.dismiss) private var dismiss
    let block: Block

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(block.versions.reversed().enumerated()), id: \.offset) { k, v in
                    Section(k == 0 ? "Now · \(v.at.formatted(date: .abbreviated, time: .shortened))" : v.at.formatted(date: .abbreviated, time: .shortened)) {
                        Text(v.body).font(.callout).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle(block.title.isEmpty ? "Versions" : block.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

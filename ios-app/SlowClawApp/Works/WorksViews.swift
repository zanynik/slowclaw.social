import SwiftUI

/// What journaling has produced: the latest blocks of every work, newest first.
struct FeedView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var cloud: CloudSync
    @ObservedObject private var writer = OpenWriter.shared

    var body: some View {
        NavigationStack {
            Group {
                if works.feed.isEmpty {
                    ScrollView {
                        VStack(spacing: 14) {
                            OpenStatus()
                            if cloud.syncs || writer.mapsIdeas {
                                ContentUnavailableView {
                                    Label("Nothing made yet", systemImage: "sparkles")
                                } description: {
                                    Text("Keep journaling. When your journal turns into something real, like a scene, a passage or a picture, it appears here, ready to share.")
                                }
                            } else {
                                SetUpFeed()
                            }
                        }
                        .padding()
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            AgentStatus()
                            OpenStatus()
                            ForEach(works.feed) { b in
                                BlockCard(block: b, inFeed: true)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Feed")
            .refreshable { await cloud.sync(); writer.kick() }
        }
        .onDisappear { works.markLooked() }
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

/// A project's or a work's thumbnail: a picture with its title under it.
struct Thumbnail: View {
    let image: UIImage?
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Rectangle().fill(.quaternary)
                            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .foregroundStyle(.primary)
    }
}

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
}

/// The grid of projects. Each opens a folder of its works.
struct ProjectsGrid: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @Binding var filter: PieceFilter
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 12)]

    var body: some View {
        let groups = works.projects(atlas: atlas, filter)
        if groups.isEmpty { NothingFiltered(filter: filter) }
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(groups, id: \.page?.id) { group in
                NavigationLink {
                    ProjectView(pageID: group.page?.id, filter: $filter)
                } label: {
                    let first = group.works.first
                    Thumbnail(image: first.flatMap { works.thumbnail(for: $0) },
                              title: group.page?.title ?? "Other works",
                              subtitle: "\(group.works.count) \(group.works.count == 1 ? "work" : "works") · \(Self.when(first.map { works.lastActivity($0) }))",
                              symbol: first?.symbol ?? "folder")
                        .task(id: first?.updatedAt) { if let first { await works.drawThumbnail(first) } }
                }
                .buttonStyle(.plain)
            }
        }
    }
}

extension ProjectsGrid {
    /// "today", "yesterday", or a short date.
    static func when(_ d: Date?) -> String {
        guard let d else { return "" }
        if Calendar.current.isDateInToday(d) { return "today" }
        if Calendar.current.isDateInYesterday(d) { return "yesterday" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// One project: its works as thumbnails, like a folder.
struct ProjectView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    let pageID: String?
    @Binding var filter: PieceFilter
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 12)]

    var body: some View {
        let list = works.projects(atlas: atlas, filter).first { $0.page?.id == pageID }?.works ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let page = atlas.page(pageID) {
                    NavigationLink { IdeaDetailView(pageID: page.id) } label: {
                        Label("Open the idea in the atlas", systemImage: "sparkles").font(.footnote)
                    }
                }
                FilterPicker(filter: $filter)
                if list.isEmpty { NothingFiltered(filter: filter) }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(list) { w in
                        NavigationLink { WorkView(workID: w.id, filter: filter) } label: {
                            let n = works.blocks(in: w.id, filter).count
                            Thumbnail(image: works.thumbnail(for: w), title: w.title,
                                      subtitle: "\(filter.count(n)) · \(ProjectsGrid.when(works.lastActivity(w)))", symbol: w.symbol)
                                .task(id: w.updatedAt) { await works.drawThumbnail(w) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        .navigationTitle(atlas.page(pageID)?.title ?? "Other works")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One block: its work, stage, picture, text, and what the owner can do with it.
struct BlockCard: View {
    @EnvironmentObject private var works: WorksStore
    @ObservedObject private var writer = OpenWriter.shared
    let block: Block
    var inFeed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inFeed, let w = works.work(block.workID) {
                NavigationLink { WorkView(workID: w.id, focus: block.id) } label: {
                    HStack(spacing: 6) {
                        Text(w.title).font(.caption.weight(.semibold))
                        Text("· \(block.isProposal ? "Clip idea" : block.stage.label) · \(block.changedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                        Spacer()
                        if let source { Text(source.label).font(.caption2.weight(.semibold)).foregroundStyle(source.colour) }
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            // A quote card says it all in its picture.
            if !block.title.isEmpty, !isCard { Text(block.title).font(.headline) }
            if block.clip != nil {
                VoiceClipView(block: block)
            } else if let video = block.video {
                ClipView(path: video) { picture }
            } else if works.hasPicture(block) {
                picture
            }
            if !block.body.isEmpty, !isCard {
                Text(block.body)
                    .font(works.work(block.workID)?.kind == "script" && !block.isProposal ? .system(.callout, design: .monospaced) : .body)
                    .lineLimit(inFeed ? 10 : nil)
                    .textSelection(.enabled)
            }
            if !block.caption.isEmpty, !isCard {
                Text(block.caption).font(.caption).foregroundStyle(.secondary).italic()
            }
            if writer.rewriting.contains(block.id) {
                HStack(spacing: 8) { ProgressView(); Text("Changing it…").font(.footnote).foregroundStyle(.secondary) }
            }
            if block.isProposal { ProposalBar(block: block) } else { ReactionBar(block: block) }
        }
        .padding(inFeed ? 14 : 0)
        .background(inFeed && source != nil ? AnyShapeStyle(source!.colour.opacity(0.14)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14))
        .background(inFeed ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension BlockCard {
    /// Who made it. Only told apart once the open model is on trial.
    private var source: PieceSource? { writer.since == nil || CloudSync.shared.phoneOnly ? nil : block.isOpen ? .open : .claude }
    private var isCard: Bool { works.isCard(block) }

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

/// Under an idea for a short clip: nothing is made until the owner asks for it.
struct ProposalBar: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    @State private var writingNote = false

    var body: some View {
        HStack(spacing: 18) {
            if works.filmAsked(block.id) {
                Label("Your clip is made on the next run", systemImage: "clock").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Undo") { works.toggleFilm(block) }.font(.callout)
            } else {
                Button("No thanks") { withAnimation { works.toggleThumb(.down, block: block) } }.foregroundStyle(.secondary)
                Button { writingNote = true } label: { Image(systemName: "text.bubble") }
                    .accessibilityLabel("Say what to change")
                Spacer()
                Button { works.toggleFilm(block) } label: { Label("Make a short clip", systemImage: "film") }
                    .buttonStyle(.borderedProminent)
            }
        }
        .buttonStyle(.borderless)
        .sheet(isPresented: $writingNote) { NoteSheet(block: block) }
    }
}

/// Thumbs, a note, and the one button that sends the block into the world.
struct ReactionBar: View {
    @EnvironmentObject private var works: WorksStore
    @ObservedObject private var clips = ClipStore.shared
    @ObservedObject private var voiceClips = VoiceClipStore.shared
    @Environment(\.openURL) private var openURL
    let block: Block
    @State private var writingNote = false
    @State private var confirmPublish = false
    @State private var confirmWithdraw = false
    @State private var problem: String?
    @State private var publishingOpen = false

    var body: some View {
        let thumb = works.thumb(for: block.id)
        HStack(spacing: 18) {
            Button { works.toggleThumb(.up, block: block) } label: {
                Image(systemName: thumb == .up ? "hand.thumbsup.fill" : "hand.thumbsup")
            }
            .accessibilityLabel("Good")
            Button { works.toggleThumb(.down, block: block) } label: {
                Image(systemName: thumb == .down ? "hand.thumbsdown.fill" : "hand.thumbsdown")
            }
            .accessibilityLabel("Not right")
            Button { writingNote = true } label: { Image(systemName: "text.bubble") }
                .accessibilityLabel("Say what to change")
            Spacer()
            primary
        }
        .buttonStyle(.borderless)
        .font(.body)
        .sheet(isPresented: $writingNote) { NoteSheet(block: block) }
        .sheet(isPresented: $publishingOpen) { PublishSheet(block: block) }
        .confirmationDialog("Publish \"\(block.title.isEmpty ? "this" : block.title)\"\(block.isPublished ? " again, as it is now" : "")?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish") {
                if block.clip == nil { works.approve(block) } else { voiceClips.publish(block) }
            }
        } message: {
            Text(block.clip != nil
                ? "This clip, with your voice, is uploaded now. It goes to the commons on slowclaw.social, where anyone can play it, on the next run of your works agent. The rest of the recording stays on this iPhone."
                : block.isPublished
                ? "It was improved since you published it. On the next run of your works agent, this version takes the place of the public one."
                : "It goes to the commons on slowclaw.social, where anyone can read it, on the next run of your works agent. Your journal stays private.")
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
        .alert("Could not take it out", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    @ViewBuilder private var primary: some View {
        switch block.action {
        case .none:
            EmptyView()
        case .share:
            HStack(spacing: 14) {
                share
                if block.isOpen, block.clip == nil { openPublish }
            }
        case .send:
            HStack(spacing: 14) {
                share
                if let url = mailURL {
                    Button { openURL(url) } label: { Label("Send", systemImage: "paperplane") }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .publish:
            let state = works.publishState(block)
            HStack(spacing: 14) {
                share
                if state == .improved, block.clip == nil {
                    Button("Publish update") { confirmPublish = true }.buttonStyle(.bordered).font(.callout)
                } else if state == .updating {
                    Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("The update goes out soon")
                }
                if let url = block.commonsURL {
                    published(url)
                } else if let url = block.safeDoneURL {
                    Link(destination: url) { Label("Published", systemImage: "checkmark.circle") }
                } else if block.doneAt != nil {
                    Label("Published", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else if voiceClips.publishing.contains(block.id) {
                    ProgressView()
                } else if state == .queued, voiceClips.isUploaded(block) {
                    Label("Publishing soon", systemImage: "clock").foregroundStyle(.secondary).font(.callout)
                } else {
                    Button { confirmPublish = true } label: { Label("Publish", systemImage: "globe") }
                        .buttonStyle(.borderedProminent)
                        .disabled(block.clip != nil && voiceClips.files(for: block) == nil)
                }
            }
        }
    }

    private func published(_ url: URL) -> some View {
        Menu {
            Link(destination: url) { Label("Open in the commons", systemImage: "globe") }
            if let own = block.safeDoneURL { Link(destination: own) { Label("Open on \(own.host() ?? "the web")", systemImage: "safari") } }
            Button(role: .destructive) { confirmWithdraw = true } label: { Label("Take out of the commons", systemImage: "minus.circle") }
        } label: { Label("Published", systemImage: "checkmark.circle") }
    }

    /// A piece made on this phone goes out from this phone, right after the tap.
    @ViewBuilder private var openPublish: some View {
        if let url = block.commonsURL {
            if let doneAt = block.doneAt, block.revisedAt > doneAt {
                Button("Publish update") { publishingOpen = true }.buttonStyle(.bordered).font(.callout)
            }
            published(url)
        } else {
            Button { publishingOpen = true } label: { Label("Publish", systemImage: "globe") }.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var share: some View {
        // A post goes out as it is written; its title is only a label here.
        let isPost = works.work(block.workID)?.kind == "post"
        let text = isPost && !block.body.isEmpty ? block.body : [block.title, block.body].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let files = voiceClips.files(for: block) {
            ShareLink(item: files.video, subject: Text(block.title)) { Image(systemName: "square.and.arrow.up") }
            .accessibilityLabel("Share clip")
        } else if let file = block.video.flatMap({ clips.files[$0] }) {
            // Once the film has been played it is on the phone, so share the film itself.
            ShareLink(item: file, subject: Text(block.title), message: Text(block.title)) {
                Image(systemName: "square.and.arrow.up")
            }
        } else if let img = works.image(for: block) {
            let picture = Image(uiImage: img)
            let words = isPost ? text : block.caption.isEmpty ? block.title : block.caption
            ShareLink(item: picture, subject: Text(block.title), message: works.isCard(block) ? nil : Text(words),
                      preview: SharePreview(block.title.isEmpty ? "Picture" : block.title, image: picture)) {
                Image(systemName: "square.and.arrow.up")
            }
        } else {
            ShareLink(item: text, subject: Text(block.title)) { Image(systemName: "square.and.arrow.up") }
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

struct NoteSheet: View {
    @EnvironmentObject private var works: WorksStore
    @Environment(\.dismiss) private var dismiss
    let block: Block
    @State private var text = ""
    @StateObject private var spoken = SpokenNote()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SpokenNoteField(prompt: "What should change?", text: $text, spoken: spoken)
                } footer: {
                    Text(block.isOpen ? "The open model changes it now, on this iPhone. Your note stays here." : "Your works agent reads this on its next run and changes the block. You can also just say it in a journal entry.")
                }
                let notes = works.reactions(for: block.id).filter { $0.kind == .note }
                if !notes.isEmpty {
                    Section("Earlier notes") {
                        ForEach(notes) { n in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.note)
                                Text(n.createdAt.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(block.title.isEmpty ? "Note" : block.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { works.addNote(text, block: block); dismiss() }
                        .disabled(spoken.phase != .idle || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .spokenNote(spoken, text: $text)
        .presentationDetents([.medium, .large])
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

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let w = works.work(workID) {
                        VStack(alignment: .leading, spacing: 6) {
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

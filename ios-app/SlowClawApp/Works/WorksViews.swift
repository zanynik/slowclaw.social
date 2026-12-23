import SwiftUI

/// What journaling has produced: the latest blocks of every work, newest first.
struct FeedView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var cloud: CloudSync
    @AppStorage("slowclaw.feed.since-last-look") private var sinceLastLook = false
    /// Captured when the feed opens, so highlights stay put while reading.
    @State private var since: Date?

    var body: some View {
        NavigationStack {
            Group {
                if works.feed.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing made yet", systemImage: "sparkles")
                    } description: {
                        Text("Keep journaling. When your journal turns into something real, like a scene, a passage or a picture, it appears here, ready to share.")
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            AgentStatus()
                            HighlightLegend(sinceLastLook: sinceLastLook)
                            ForEach(works.feed) { b in
                                BlockCard(block: b, since: sinceLastLook ? since : nil, inFeed: true)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Feed")
            .toolbar {
                Menu {
                    Picker("Highlight", selection: $sinceLastLook) {
                        Text("By age: today, last 3 days").tag(false)
                        Text("New since I last looked").tag(true)
                    }
                } label: { Image(systemName: "highlighter") }
            }
            .refreshable { await cloud.sync() }
        }
        .onAppear { since = works.lastLooked ?? .distantPast }
        .onDisappear { works.markLooked() }
    }
}

/// When the works agent last ran, what it did, and a link to its Claude session.
struct AgentStatus: View {
    @EnvironmentObject private var works: WorksStore

    var body: some View {
        if let run = works.lastRun {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Agent ran \(run.startedAt.formatted(.relative(presentation: .named)))", systemImage: "gearshape.2")
                        .font(.footnote.weight(.semibold))
                    Spacer()
                    if let url = run.safeSessionURL {
                        Link(destination: url) { Label("Session", systemImage: "arrow.up.forward.app") }
                            .font(.footnote)
                    }
                }
                if !run.summary.isEmpty {
                    Text(run.summary).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - Projects (shown in Spaces)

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
        case "video": return "play.rectangle"
        case "game": return "gamecontroller"
        default: return "doc.text"
        }
    }
}

/// The grid of projects at the top of Spaces. Each opens a folder of its works.
struct ProjectsGrid: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 12)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(works.projects(atlas: atlas), id: \.page?.id) { group in
                NavigationLink {
                    ProjectView(pageID: group.page?.id)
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
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 12)]

    var body: some View {
        let list = works.projects(atlas: atlas).first { $0.page?.id == pageID }?.works ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let page = atlas.page(pageID) {
                    NavigationLink { IdeaDetailView(pageID: page.id) } label: {
                        Label("Open the idea in the atlas", systemImage: "sparkles").font(.footnote)
                    }
                }
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(list) { w in
                        NavigationLink { WorkView(workID: w.id) } label: {
                            let n = works.blocks(in: w.id).count
                            Thumbnail(image: works.thumbnail(for: w), title: w.title,
                                      subtitle: "\(n) \(n == 1 ? "part" : "parts") · \(ProjectsGrid.when(works.lastActivity(w)))", symbol: w.symbol)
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

struct HighlightLegend: View {
    var sinceLastLook: Bool

    var body: some View {
        HStack(spacing: 12) {
            if sinceLastLook {
                swatch(.today, "New since you last looked")
            } else {
                swatch(.today, "Today")
                swatch(.recent, "Last 3 days")
            }
            Spacer()
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func swatch(_ f: Freshness, _ label: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(f.highlight).frame(width: 14, height: 10)
            Text(label)
        }
    }
}

extension Freshness {
    var highlight: Color {
        switch self {
        case .today: return Color.yellow.opacity(0.45)
        case .recent: return Color.yellow.opacity(0.18)
        case .older: return .clear
        }
    }
}

/// A block's text with what arrived recently highlighted.
struct HighlightedText: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    var since: Date?
    var lineLimit: Int?

    var body: some View {
        Text(attributed)
            .font(works.work(block.workID)?.kind == "script" ? .system(.callout, design: .monospaced) : .body)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
    }

    private var attributed: AttributedString {
        var out = AttributedString()
        let now = Date()
        for p in works.pieces(for: block) {
            var part = AttributedString(p.text)
            let f = Freshness.of(p.at, now: now, since: since)
            if f != .older { part.backgroundColor = f.highlight }
            out += part
        }
        return out
    }
}

/// One block: its work, stage, picture, text, and what the owner can do with it.
struct BlockCard: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    var since: Date?
    var inFeed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if inFeed, let w = works.work(block.workID) {
                NavigationLink { WorkView(workID: w.id, focus: block.id) } label: {
                    HStack(spacing: 6) {
                        Text(w.title).font(.caption.weight(.semibold))
                        Text("· \(block.stage.label) · \(block.changedAt.formatted(.relative(presentation: .named)))")
                            .font(.caption)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            if !block.title.isEmpty { Text(block.title).font(.headline) }
            if let video = block.video {
                ClipView(path: video) { picture }
            } else if works.hasPicture(block) {
                picture
            }
            if !block.body.isEmpty {
                HighlightedText(block: block, since: since, lineLimit: inFeed ? 10 : nil)
            }
            if !block.caption.isEmpty {
                Text(block.caption).font(.caption).foregroundStyle(.secondary).italic()
            }
            ReactionBar(block: block)
        }
        .padding(inFeed ? 14 : 0)
        .background(inFeed ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14))
    }
}

extension BlockCard {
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
        .accessibilityLabel(block.caption.isEmpty ? block.title : block.caption)
        .task(id: block.updatedAt) { await works.drawPicture(block) }
    }
}

/// Thumbs, a note, and the one button that sends the block into the world.
struct ReactionBar: View {
    @EnvironmentObject private var works: WorksStore
    @ObservedObject private var clips = ClipStore.shared
    @Environment(\.openURL) private var openURL
    let block: Block
    @State private var writingNote = false
    @State private var confirmPublish = false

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
        .confirmationDialog("Publish \"\(block.title.isEmpty ? "this" : block.title)\"?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish") { works.approve(block) }
        } message: {
            Text("It goes out on the next run of your works agent, usually within a few hours.")
        }
    }

    @ViewBuilder private var primary: some View {
        switch block.action {
        case .none:
            EmptyView()
        case .share:
            share
        case .send:
            HStack(spacing: 14) {
                share
                if let url = mailURL {
                    Button { openURL(url) } label: { Label("Send", systemImage: "paperplane") }
                        .buttonStyle(.borderedProminent)
                }
            }
        case .publish:
            HStack(spacing: 14) {
                share
                if let url = block.safeDoneURL {
                    Link(destination: url) { Label("Published", systemImage: "checkmark.circle") }
                } else if block.doneAt != nil {
                    Label("Published", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else if works.approved(block.id) {
                    Label("Publishing soon", systemImage: "clock").foregroundStyle(.secondary).font(.callout)
                } else {
                    Button { confirmPublish = true } label: { Label("Publish", systemImage: "globe") }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    @ViewBuilder private var share: some View {
        let text = [block.title, block.body].filter { !$0.isEmpty }.joined(separator: "\n\n")
        if let file = block.video.flatMap({ clips.files[$0] }) {
            // Once the film has been played it is on the phone, so share the film itself.
            ShareLink(item: file, subject: Text(block.title), message: Text(block.title)) {
                Image(systemName: "square.and.arrow.up")
            }
        } else if let img = works.image(for: block) {
            let picture = Image(uiImage: img)
            ShareLink(item: picture, subject: Text(block.title), message: Text(block.caption.isEmpty ? block.title : block.caption),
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
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What should change? Use the microphone on the keyboard to speak.", text: $text, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($focused)
                } footer: {
                    Text("Your works agent reads this on its next run and changes the block. You can also just say it in a journal entry.")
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
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A whole work, block by block, with what is new highlighted.
struct WorkView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
    let workID: String
    var focus: String?
    @AppStorage("slowclaw.feed.since-last-look") private var sinceLastLook = false
    @State private var since: Date?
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
                        HighlightLegend(sinceLastLook: sinceLastLook)
                    }
                    ForEach(works.blocks(in: workID)) { b in
                        VStack(alignment: .leading, spacing: 6) {
                            BlockCard(block: b, since: sinceLastLook ? since : nil)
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
                since = works.lastLooked ?? .distantPast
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

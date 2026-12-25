import SwiftUI

/// Colour of an idea's status, the same as the atlas on the web.
extension AtlasStatus {
    var color: Color {
        switch self {
        case .spark: return .yellow
        case .exploring: return .cyan
        case .building: return .red
        case .shipped: return .green
        case .parked: return .gray
        case .deadEnd: return .purple
        }
    }
}

/// The map of ideas: areas, the ideas in them, and each idea's path.
struct AtlasView: View {
    @EnvironmentObject private var atlas: AtlasStore
    @State private var search = ""
    @State private var showNewIdea = false
    @State private var showNewArea = false
    @State private var newAreaName = ""

    private var matches: [AtlasPage] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return atlas.visiblePages.filter { $0.title.localizedCaseInsensitiveContains(q) || $0.summary.localizedCaseInsensitiveContains(q) }
            .sorted { $0.title.localizedCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        List {
            if atlas.visiblePages.isEmpty {
                ContentUnavailableView("No ideas yet", systemImage: "sparkles",
                                       description: Text("Add an idea, and new journal entries that move it will be linked to it."))
            }
            if let p = atlas.mappingProgress {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                        HStack {
                            Text("Linking \(p.done) of \(p.total) entries…").font(.footnote)
                            Spacer()
                            Button("Stop") { atlas.cancelMapping() }.font(.footnote)
                        }
                    }
                }
            } else if !atlas.visiblePages.isEmpty, atlas.unmappedOlderCount > 0 {
                Section {
                    Button {
                        atlas.mapOlder()
                    } label: {
                        Label("Link \(atlas.unmappedOlderCount) older \(atlas.unmappedOlderCount == 1 ? "entry" : "entries") to ideas", systemImage: "link")
                    }
                } footer: {
                    Text("New entries are linked automatically. This reads older ones once, on this iPhone.")
                }
            }
            if !search.isEmpty {
                Section("Ideas") {
                    ForEach(matches) { p in IdeaLink(page: p) }
                }
            } else {
                ForEach(atlas.visibleDomains) { d in
                    let top = atlas.pages(in: d.id)
                    if !top.isEmpty {
                        Section {
                            ForEach(top) { p in
                                IdeaLink(page: p)
                                ForEach(atlas.children(of: p.id)) { child in IdeaLink(page: child, indent: true) }
                            }
                        } header: {
                            Text(d.title.isEmpty ? d.id : d.title)
                        }
                    }
                }
                let loose = atlas.homeless
                if !loose.isEmpty {
                    Section("Not in an area") {
                        ForEach(loose) { p in IdeaLink(page: p) }
                    }
                }
            }
        }
        .searchable(text: $search, prompt: "Search ideas")
        .navigationTitle("Idea atlas")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showNewIdea = true } label: { Label("New idea", systemImage: "lightbulb") }
                    Button { showNewArea = true } label: { Label("New area", systemImage: "square.stack") }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add")
            }
        }
        .sheet(isPresented: $showNewIdea) { NewIdeaView() }
        .alert("New area", isPresented: $showNewArea) {
            TextField("Name", text: $newAreaName)
            Button("Add") {
                let name = newAreaName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { atlas.addDomain(title: name) }
                newAreaName = ""
            }
            Button("Cancel", role: .cancel) { newAreaName = "" }
        }
    }
}

private struct IdeaLink: View {
    @EnvironmentObject private var atlas: AtlasStore
    let page: AtlasPage
    var indent = false

    var body: some View {
        NavigationLink {
            IdeaDetailView(pageID: page.id)
        } label: {
            HStack(spacing: 10) {
                Circle().fill(page.status.color).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).lineLimit(2)
                    let steps = atlas.path(of: page.id).count
                    Text(page.status.label + (steps > 0 ? " · \(steps) \(steps == 1 ? "entry" : "entries")" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.leading, indent ? 18 : 0)
        }
    }
}

struct NewIdeaView: View {
    @EnvironmentObject private var atlas: AtlasStore
    @Environment(\.dismiss) private var dismiss
    var parentID: String? = nil
    @State private var title = ""
    @State private var summary = ""
    @State private var domainID: String = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("What is it? (optional)", text: $summary, axis: .vertical).lineLimit(2...6)
                if parentID == nil {
                    Picker("Area", selection: $domainID) {
                        Text("None").tag("")
                        ForEach(atlas.visibleDomains) { d in Text(d.title).tag(d.id) }
                    }
                }
            }
            .navigationTitle(parentID == nil ? "New idea" : "New piece")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        atlas.addPage(title: title, domainID: domainID.isEmpty ? nil : domainID, parentID: parentID, summary: summary)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct IdeaDetailView: View {
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    let pageID: String
    @State private var title = ""
    @State private var summary = ""
    @State private var kind = ""
    @State private var links = ""
    /// The idea as the fields were filled from it, so that only what was typed here is saved.
    @State private var opened: AtlasPage?
    @State private var showNewPiece = false
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let p = atlas.page(pageID) {
                Form {
                    Section {
                        TextField("Title", text: $title, axis: .vertical).font(.title3.weight(.semibold))
                        TextField("What is it?", text: $summary, axis: .vertical).lineLimit(2...10)
                    }
                    if let thinking = p.thinking {
                        Section {
                            Text(thinking).font(.callout).textSelection(.enabled)
                        } header: { Text("Where my thinking stands") } footer: {
                            Text("Written by your works agent from the entries below, and renewed when a new one changes it.")
                        }
                    }
                    Section {
                        Picker("Status", selection: Binding(get: { p.status }, set: { s in atlas.updatePage(pageID) { $0.status = s } })) {
                            ForEach(AtlasStatus.allCases) { s in Text(s.label).tag(s) }
                        }
                        Picker("Part of", selection: Binding(get: { p.parentID ?? "" }, set: { v in atlas.updatePage(pageID) { $0.parentID = v.isEmpty ? nil : v } })) {
                            Text("Nothing, it stands on its own").tag("")
                            ForEach(atlas.visiblePages.filter { $0.id != pageID && $0.parentID == nil && atlas.children(of: pageID).isEmpty }
                                .sorted { $0.title.localizedCompare($1.title) == .orderedAscending }) { x in
                                Text(x.title).tag(x.id)
                            }
                        }
                        if atlas.page(p.parentID) == nil {
                            Picker("Area", selection: Binding(get: { p.domainID ?? "" }, set: { v in atlas.updatePage(pageID) { $0.domainID = v.isEmpty ? nil : v } })) {
                                Text("None").tag("")
                                ForEach(atlas.visibleDomains) { d in Text(d.title).tag(d.id) }
                            }
                        }
                        TextField("Kind (book, app, film…)", text: $kind)
                    }
                    let kids = atlas.children(of: pageID)
                    if p.parentID == nil {
                        Section("Pieces") {
                            ForEach(kids) { k in IdeaLink(page: k) }
                            Button { showNewPiece = true } label: { Label("Add a piece", systemImage: "plus") }
                        }
                    }
                    Section {
                        ForEach(p.safeLinks, id: \.url) { l in
                            if let url = URL(string: l.url) { Link(l.label.isEmpty ? l.url : l.label, destination: url) }
                        }
                        TextField("One per line: Label | https://…", text: $links, axis: .vertical)
                            .font(.footnote).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } header: { Text("Links") }
                    let path = atlas.path(of: pageID)
                    Section(path.isEmpty ? "Path" : "Path · \(path.count)") {
                        if path.isEmpty {
                            Text("Journal entries that move this idea will show here.").foregroundStyle(.secondary)
                        }
                        ForEach(path) { s in SnippetRow(snippet: s, showsIdeas: false) }
                    }
                    Section {
                        Button("Delete idea", role: .destructive) { confirmDelete = true }
                    }
                }
                .onAppear {
                    guard opened == nil else { return }
                    title = p.title; summary = p.summary; kind = p.kind
                    links = p.links.map { ($0.label.isEmpty ? "" : $0.label + " | ") + $0.url }.joined(separator: "\n")
                    opened = p
                }
                .onDisappear(perform: save)
                .sheet(isPresented: $showNewPiece) { NewIdeaView(parentID: pageID) }
                .confirmationDialog("Delete this idea?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete idea", role: .destructive) { atlas.deletePage(pageID); dismiss() }
                    Button("Keep", role: .cancel) {}
                } message: {
                    Text("Journal entries stay; they are only unlinked from it.")
                }
            } else {
                ContentUnavailableView("Idea deleted", systemImage: "trash")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        guard let p = opened, atlas.page(pageID) != nil else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = Self.parseLinks(links)
        if (t.isEmpty ? p.title : t) != p.title || summary != p.summary || kind != p.kind || parsed != p.links {
            atlas.updatePage(pageID) {
                if !t.isEmpty, t != p.title { $0.title = t }
                if summary != p.summary { $0.summary = summary }
                if kind != p.kind { $0.kind = kind }
                if parsed != p.links { $0.links = parsed }
            }
            opened = atlas.page(pageID)
        }
    }

    /// "Label | https://…" per line; lines without an https address are dropped.
    static func parseLinks(_ text: String) -> [AtlasLink] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let (label, url) = parts.count == 2 ? (parts[0], parts[1]) : ("", parts.first ?? "")
            guard url.lowercased().hasPrefix("https://"), URL(string: url) != nil else { return nil }
            return AtlasLink(label: label, url: url)
        }
    }
}

/// One step on an idea's path; opens the journal entry it came from.
struct SnippetRow: View {
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
    let snippet: AtlasSnippet
    var showsIdeas = true

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 4) {
            Label(snippet.type.label + " · " + snippet.at.dayLabel, systemImage: snippet.type.symbol)
                .font(.caption).foregroundStyle(snippet.type == .deadEnd ? Color.purple : Color.secondary)
            Text(snippet.text).font(.callout)
            if !snippet.reflection.isEmpty, snippet.reflection != AtlasStore.manualMark {
                Text(snippet.reflection).font(.caption).foregroundStyle(.secondary).italic()
            }
            if showsIdeas {
                Text(snippet.pageIDs.compactMap { atlas.page($0)?.title }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if let jid = snippet.journalID, let j = store.journal(jid), !j.deleted {
            NavigationLink { JournalDetailView(journalID: jid) } label: { content }
        } else {
            content
        }
    }
}

/// In a journal entry: the ideas it moves, with a way to change them.
struct JournalIdeasSection: View {
    @EnvironmentObject private var atlas: AtlasStore
    let journal: Journal
    @State private var editing = false

    var body: some View {
        if !atlas.visiblePages.isEmpty, journal.status == .ready {
            let snippet = atlas.snippet(forJournal: journal.id)
            Section {
                if let snippet, !snippet.pageIDs.isEmpty {
                    ForEach(snippet.pageIDs.compactMap { atlas.page($0) }) { p in
                        NavigationLink { IdeaDetailView(pageID: p.id) } label: {
                            Label(p.title, systemImage: snippet.type.symbol)
                        }
                    }
                }
                Button(snippet?.pageIDs.isEmpty == false ? "Change ideas" : "Link to ideas") { editing = true }
            } header: {
                Text(snippet.map { "Ideas · " + $0.type.label } ?? "Ideas")
            }
            .sheet(isPresented: $editing) { LinkIdeasView(journal: journal) }
        }
    }
}

struct LinkIdeasView: View {
    @EnvironmentObject private var atlas: AtlasStore
    @Environment(\.dismiss) private var dismiss
    let journal: Journal
    @State private var chosen: Set<String> = []
    @State private var type: SnippetType = .note
    @State private var suggested: [String] = []
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("What kind of step", selection: $type) {
                        ForEach(SnippetType.allCases) { t in Text(t.label).tag(t) }
                    }
                }
                if !suggested.isEmpty, search.isEmpty {
                    Section("Closest ideas") { ForEach(suggested, id: \.self) { id in row(id) } }
                }
                Section(search.isEmpty ? "All ideas" : "Matches") {
                    ForEach(atlas.visiblePages.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                        .filter { search.isEmpty ? !suggested.contains($0.id) : true }
                        .sorted { $0.title.localizedCompare($1.title) == .orderedAscending }) { p in row(p.id) }
                }
            }
            .searchable(text: $search, prompt: "Search ideas")
            .navigationTitle("Ideas this moves")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        atlas.setLinksByHand(journal: journal, pageIDs: Array(chosen).sorted(), type: type)
                        dismiss()
                    }
                }
            }
            .task {
                if let s = atlas.snippet(forJournal: journal.id) { chosen = Set(s.pageIDs); type = s.type }
                suggested = await atlas.shortlist(for: journal.body, limit: 5).map(\.page.id)
            }
        }
    }

    @ViewBuilder
    private func row(_ id: String) -> some View {
        if let p = atlas.page(id) {
            Button {
                if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
            } label: {
                HStack {
                    Text(p.title).foregroundStyle(.primary)
                    Spacer()
                    if chosen.contains(id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                }
            }
        }
    }
}

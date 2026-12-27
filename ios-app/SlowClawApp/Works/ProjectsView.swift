import SwiftUI

/// Projects: everything your journals have grown into. First the collections as covers, then the single pieces, and the idea atlas.
struct ProjectsView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var cloud: CloudSync
    @State private var filter = PieceFilter.all
    @State private var newBook = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let page = Commons.authorPage(works.authorID) {
                        Link(destination: page) {
                            ProjectsLinkRow(title: "My public page", subtitle: "What others see of you in the commons", symbol: "globe", mark: "arrow.up.right")
                        }
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    let everything = works.collections().count + works.singles().count
                    if everything == 0 {
                        ContentUnavailableView {
                            Label("No projects yet", systemImage: "square.grid.2x2")
                        } description: {
                            Text("Keep journaling. What your journals grow into appears here.")
                        }
                    } else {
                        FilterPicker(filter: $filter)
                        let collections = works.collections(filter), singles = works.singles(filter)
                        if collections.isEmpty, singles.isEmpty { NothingFiltered(filter: filter) }
                        if !collections.isEmpty { CollectionsGrid(list: collections, filter: filter) }
                        if !singles.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Single pieces").font(.headline)
                                ForEach(singles, id: \.kind) { group in
                                    NavigationLink { SinglesView(kind: group.kind, filter: filter) } label: {
                                        ProjectsLinkRow(title: SinglesView.name(group.kind), subtitle: filter.count(group.pieces.count), symbol: SinglesView.symbol(group.kind))
                                    }
                                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }
                    }
                    if !works.disliked.isEmpty {
                        NavigationLink { DislikedView() } label: {
                            ProjectsLinkRow(title: "Disliked", subtitle: "Taken out of your Feed: \(works.disliked.count)", symbol: "hand.thumbsdown")
                        }
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                    }
                    NavigationLink { AtlasView() } label: {
                        ProjectsLinkRow(title: "Idea atlas", subtitle: "\(atlas.visiblePages.count) ideas and every step on them", symbol: "sparkles")
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .navigationTitle("Projects")
            .refreshable { await cloud.sync() }
            .toolbar {
                if works.canGather(into: nil).count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        Button { newBook = true } label: { Label("New book", systemImage: "plus") }
                    }
                }
            }
            .sheet(isPresented: $newBook) { BookSheet() }
        }
    }
}

/// What a thumbs-down took out of the Feed.
struct DislikedView: View {
    @EnvironmentObject private var works: WorksStore

    var body: some View {
        BlockScroll {
            LazyVStack(spacing: 14) {
                Text(works.disliked.isEmpty ? "Nothing here. A piece you dislike moves here from the Feed." : "Tap the filled thumb again to bring a piece back to the Feed, or comment to ask for another version.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(works.disliked) { BlockCard(block: $0, inFeed: true) }
            }
            .padding()
        }
        .navigationTitle("Disliked")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// All, Drafts or Published.
struct FilterPicker: View {
    @Binding var filter: PieceFilter

    var body: some View {
        Picker("Show", selection: $filter) {
            ForEach(PieceFilter.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

/// Said when the filter leaves nothing.
struct NothingFiltered: View {
    let filter: PieceFilter

    var body: some View {
        Text(filter == .published ? "Nothing published yet. Tap Publish on a piece you like." : "No drafts here: everything is published.")
            .font(.callout).foregroundStyle(.secondary)
    }
}

struct ProjectsLinkRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    var mark = "chevron.right"

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: mark).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .contentShape(Rectangle())
    }
}

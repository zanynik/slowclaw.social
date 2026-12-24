import SwiftUI

/// Projects: everything your journals have grown into, as thumbnails, and the idea atlas.
struct ProjectsView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var cloud: CloudSync

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if works.visibleWorks.isEmpty {
                        ContentUnavailableView {
                            Label("No projects yet", systemImage: "square.grid.2x2")
                        } description: {
                            Text("Keep journaling. Each thing your journals grow into, a script, an essay, a book, appears here as a project.")
                        }
                    } else {
                        ProjectsGrid()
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
        }
    }
}

struct ProjectsLinkRow: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .contentShape(Rectangle())
    }
}

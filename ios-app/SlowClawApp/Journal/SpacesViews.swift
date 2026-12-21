import SwiftUI
import UIKit

/// Spaces: your projects as thumbnails, the idea atlas, and (tucked away) the journal spaces
/// that new entries are filed into.
struct SpacesView: View {
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var store: Store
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
                    VStack(spacing: 0) {
                        NavigationLink { AtlasView() } label: {
                            SpacesLinkRow(title: "Idea atlas", subtitle: "\(atlas.visiblePages.count) ideas and every step on them", symbol: "sparkles")
                        }
                        Divider().padding(.leading, 44)
                        NavigationLink { JournalSpacesView() } label: {
                            SpacesLinkRow(title: "Journal spaces", subtitle: "Where entries are filed, with their to-dos and questions", symbol: "tray.2")
                        }
                    }
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
            }
            .navigationTitle("Spaces")
            .refreshable { await cloud.sync() }
        }
    }
}

struct SpacesLinkRow: View {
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

/// The spaces new journals are filed into (Work, Family…), with unsorted entries.
struct JournalSpacesView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var atlas: AtlasStore
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var processor: Processor
    @EnvironmentObject private var cloud: CloudSync
    @State private var newSpaceName = ""
    @State private var showNewSpace = false
    @State private var pendingDelete: Space?

    var body: some View {
            List {
                let unsorted = store.unsortedJournals
                if !unsorted.isEmpty || processor.bulkProgress != nil {
                    Section {
                        if let p = processor.bulkProgress {
                            VStack(alignment: .leading, spacing: 6) {
                                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                                HStack {
                                    Text("Organizing \(p.done) of \(p.total)…").font(.footnote)
                                    Spacer()
                                    Button("Stop") { processor.cancelBulk() }.font(.footnote)
                                }
                            }
                        } else {
                            Button {
                                processor.organizeAllUnsorted()
                            } label: {
                                Label("Organize \(unsorted.count) unsorted \(unsorted.count == 1 ? "entry" : "entries")",
                                      systemImage: "sparkles")
                            }
                            NavigationLink {
                                UnsortedView()
                            } label: {
                                Label("View unsorted", systemImage: "tray")
                            }
                        }
                    } footer: {
                        if let reason = OnDeviceAI.unavailableReason { Text(reason) }
                    }
                }

                Section {
                    ForEach(store.visibleSpaces) { space in
                        NavigationLink(value: space.id) { SpaceRow(space: space) }
                    }
                    .onMove { store.moveSpace(from: $0, to: $1) }
                    .onDelete { offsets in
                        let list = store.visibleSpaces
                        if let i = offsets.first, list.indices.contains(i) { pendingDelete = list[i] }
                    }
                } footer: {
                    Text("New journals are filed into a space automatically. To-dos, ideas and questions from them collect here.")
                }
            }
            .navigationTitle("Journal spaces")
            .navigationDestination(for: String.self) { id in SpaceDetailView(spaceID: id) }
            .refreshable { await cloud.sync() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNewSpace = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New space")
                }
            }
            .alert("New space", isPresented: $showNewSpace) {
                TextField("Name", text: $newSpaceName)
                Button("Add") {
                    let name = newSpaceName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { store.addSpace(name: name) }
                    newSpaceName = ""
                }
                Button("Cancel", role: .cancel) { newSpaceName = "" }
            }
            .confirmationDialog("Delete this space?",
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { space in
                Button("Delete “\(space.name)”", role: .destructive) { store.deleteSpace(space.id) }
                Button("Keep", role: .cancel) {}
            } message: { _ in
                Text("Its journal entries are kept and become unsorted. Its to-dos, ideas, questions and notes are removed.")
            }
    }
}

struct SpaceRow: View {
    @EnvironmentObject private var store: Store
    let space: Space

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: space.icon)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(space.name).font(.headline)
                let count = store.journals(in: space.id).count
                let todos = store.openTodoCount(space.id)
                Text("\(count) \(count == 1 ? "entry" : "entries")" + (todos > 0 ? " · \(todos) to-do\(todos == 1 ? "" : "s")" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SpaceDetailView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var processor: Processor
    let spaceID: String
    @State private var adding: ItemKind?
    @State private var newText = ""
    @State private var showDone = false
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var addFocused: Bool

    var body: some View {
        if let space = store.space(spaceID) {
            List {
                summarySection(space)
                ForEach(ItemKind.allCases) { kind in
                    itemSection(kind)
                }
                let journals = store.journals(in: spaceID)
                Section("Journal entries (\(journals.count))") {
                    if journals.isEmpty {
                        Text("No entries yet.").foregroundStyle(.secondary)
                    }
                    ForEach(journals.prefix(50)) { j in
                        NavigationLink {
                            JournalDetailView(journalID: j.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(j.displayTitle).lineLimit(1)
                                Text(j.createdAt.dayLabel).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(space.name)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { newName = space.name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        Menu {
                            ForEach(SpaceIcons.all, id: \.self) { icon in
                                Button { store.updateSpace(spaceID) { $0.icon = icon } } label: { Label(icon, systemImage: icon) }
                            }
                        } label: { Label("Icon", systemImage: space.icon) }
                        Button { store.clearDone(in: spaceID) } label: { Label("Clear done to-dos", systemImage: "checkmark.circle.badge.xmark") }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("More")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .alert("Rename space", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") {
                    let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty { store.updateSpace(spaceID) { $0.name = n } }
                }
                Button("Cancel", role: .cancel) {}
            }
        } else {
            ContentUnavailableView("Space deleted", systemImage: "square.grid.2x2")
        }
    }

    @ViewBuilder
    private func summarySection(_ space: Space) -> some View {
        Section {
            if processor.summarizing.contains(spaceID) {
                HStack { ProgressView(); Text("Reading your entries…").foregroundStyle(.secondary) }
            } else if space.summary.isEmpty {
                Text(OnDeviceAI.isAvailable ? "Tap refresh for a short overview of what's been on your mind here."
                                           : "Overviews need Apple Intelligence.")
                    .foregroundStyle(.secondary)
            } else {
                Text(space.summary)
            }
        } header: {
            HStack {
                Text("Overview")
                Spacer()
                if OnDeviceAI.isAvailable {
                    Button {
                        Task { await processor.refreshSummary(spaceID: spaceID) }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh overview")
                    .disabled(processor.summarizing.contains(spaceID) || store.journals(in: spaceID).isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private func itemSection(_ kind: ItemKind) -> some View {
        let all = store.items(in: spaceID).filter { $0.kind == kind }
        let open = all.filter { !$0.done }
        let done = all.filter(\.done)
        Section {
            ForEach(open) { item in ItemRow(item: item) }
                .onDelete { offsets in for i in offsets { store.updateItem(open[i].id) { $0.deleted = true } } }
            if adding == kind {
                TextField("New \(kind.singular.lowercased())", text: $newText)
                    .focused($addFocused)
                    .submitLabel(.done)
                    .onSubmit { commitAdd(kind) }
            }
            if kind == .todo && !done.isEmpty {
                DisclosureGroup("Done (\(done.count))", isExpanded: $showDone) {
                    ForEach(done) { item in ItemRow(item: item) }
                        .onDelete { offsets in for i in offsets { store.updateItem(done[i].id) { $0.deleted = true } } }
                }
            }
        } header: {
            HStack {
                Label(kind.label, systemImage: kind.symbol)
                Spacer()
                Button {
                    if adding == kind { commitAdd(kind) } else { adding = kind; newText = ""; addFocused = true }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add \(kind.singular.lowercased())")
            }
        }
    }

    private func commitAdd(_ kind: ItemKind) {
        store.addItem(spaceID: spaceID, kind: kind, text: newText)
        newText = ""
        adding = nil
    }
}

struct ItemRow: View {
    @EnvironmentObject private var store: Store
    let item: SpaceItem
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if item.kind == .todo {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    store.updateItem(item.id) { $0.done.toggle() }
                } label: {
                    Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(item.done ? Color.green : Color.secondary)
                        .font(.title3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.done ? "Mark as not done" : "Mark as done")
            } else {
                Image(systemName: item.kind.symbol).foregroundStyle(.secondary)
            }
            if editing {
                TextField("", text: $text, axis: .vertical)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onSubmit { commit() }
                    .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                Button("Done") { commit() }.font(.caption)
            } else {
                // A single tap on the text edits it in place.
                Text(item.text)
                    .strikethrough(item.done)
                    .foregroundStyle(item.done ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { startEditing() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Edit")
            }
        }
        .contextMenu {
            Button { startEditing() } label: { Label("Edit", systemImage: "pencil") }
            if let jid = item.journalID, store.journal(jid) != nil {
                Text("From: \(store.journal(jid)?.displayTitle ?? "")")
            }
            Button(role: .destructive) { store.updateItem(item.id) { $0.deleted = true } } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func startEditing() {
        text = item.text
        editing = true
    }

    private func commit() {
        guard editing else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { store.updateItem(item.id) { $0.text = t } }
        editing = false
    }
}

struct UnsortedView: View {
    @EnvironmentObject private var store: Store
    var body: some View {
        List(store.unsortedJournals) { j in
            NavigationLink {
                JournalDetailView(journalID: j.id)
            } label: {
                VStack(alignment: .leading) {
                    Text(j.displayTitle).lineLimit(1)
                    Text(j.createdAt.dayLabel).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Unsorted")
    }
}

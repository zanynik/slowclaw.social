import SwiftUI

/// A collection as it stands on a shelf: its drawing with the title under it. The public page draws it the same way (web/commons.css).
struct CoverView: View {
    @EnvironmentObject private var works: WorksStore
    let work: Work
    var titleFont: Font = .system(.headline, design: .serif)

    private static let paper = Color(red: 0.98, green: 0.96, blue: 0.92)
    private static let ink = Color(red: 0.17, green: 0.15, blue: 0.13)

    var body: some View {
        Self.paper
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay {
                GeometryReader { g in
                    VStack(alignment: .leading, spacing: 0) {
                        ZStack {
                            if let image = works.thumbnail(for: work) {
                                Image(uiImage: image).resizable().scaledToFill()
                            } else {
                                Rectangle().fill(Self.ink.opacity(0.08))
                                Image(systemName: work.symbol).font(.largeTitle).foregroundStyle(Self.ink.opacity(0.4))
                            }
                        }
                        .frame(width: g.size.width, height: g.size.width * 0.75)
                        .clipped()
                        Text(work.title).font(titleFont).foregroundStyle(Self.ink)
                            .minimumScaleFactor(0.6).multilineTextAlignment(.leading)
                            .padding(.leading, 12).padding([.trailing, .vertical], 9)
                            .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .leading, endPoint: .trailing).frame(width: 5)
            }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 8, topTrailingRadius: 8))
            .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(work.title)
            .task(id: work.updatedAt) { await works.drawThumbnail(work) }
    }
}

/// An idea for a book, in the Feed: the book as it would be, and what is in it.
struct BookIdeaView: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block

    var body: some View {
        let pieces = (block.gathers ?? []).compactMap { id in works.blocks.first { $0.id == id && !$0.deleted } }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                if let w = works.work(block.workID) { CoverView(work: w, titleFont: .system(.subheadline, design: .serif).weight(.semibold)).frame(width: 120) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("You have \(pieces.count) pieces that belong together. Make them a book?").font(.headline)
                    if !block.body.isEmpty { Text(block.body).font(.callout) }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(pieces.enumerated()), id: \.element.id) { n, b in
                    Text("\(n + 1). \(b.title.isEmpty ? String(b.body.prefix(60)) : b.title)").font(.callout)
                }
            }
            if let gaps = works.work(block.workID)?.gaps, !gaps.isEmpty { StillMissing(text: gaps) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StillMissing: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Still missing").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.callout)
        }
    }
}

/// The step that is left to the owner on an idea for a book. Making it is private, unless pieces of it are public already.
struct MakeBookButton: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    @State private var making = false
    @State private var confirm = false
    @State private var problem: String?

    var body: some View {
        Group {
            if making { ProgressView() } else {
                Button { if somePublic { confirm = true } else { make() } } label: { Label("Make book", systemImage: "book.closed") }
                    .buttonStyle(.borderedProminent)
            }
        }
        .confirmationDialog("Make this book?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Make book") { make() }
        } message: { Text(BookSheet.publicNote) }
        .alert("Could not make the book", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private var somePublic: Bool { works.blocks.contains { (block.gathers ?? []).contains($0.id) && $0.commonsID != nil } }

    private func make() {
        making = true
        Task {
            do { try await works.makeBook(block) } catch { problem = BookSheet.explain(error.localizedDescription) }
            making = false
        }
    }
}

/// Makes a book from pieces that are there, or changes the title, the order and the pieces of one.
struct BookSheet: View {
    @EnvironmentObject private var works: WorksStore
    @ObservedObject private var shelf = BookShelf.shared
    @Environment(\.dismiss) private var dismiss
    /// Nil for a new book.
    var workID: String?
    @State private var title = ""
    @State private var chosen: [Block] = []
    @State private var saving = false
    @State private var problem: String?
    @State private var confirmApart = false

    static let publicNote = "Some of its pieces are published. Your public page then shows them as this book, with its title and cover."

    static func explain(_ code: String) -> String {
        switch code {
        case "NO_PIECES": return "Choose at least one piece."
        case "NO_BOOK": return "This book is not here any more. Pull to refresh and try again."
        case "TITLE_MISSING": return "Give the book a title."
        case "TOO_MANY": return "That is too much at once. Try again with less, or tomorrow."
        default: return code
        }
    }

    var body: some View {
        let ids = Set(chosen.map(\.id))
        // Pieces of the open model and older ones of the works agent live in different places, so a new book holds one sort.
        let sort = workID == nil ? chosen.first?.isOpen : nil
        let more = works.canGather(into: workID).filter { !ids.contains($0.id) && (sort == nil || $0.isOpen == sort) }
        // Pieces that a book was written with stay in it; gathered ones can go back.
        let canTakeApart = workID != nil && !chosen.isEmpty && !works.blocks.contains { $0.workID == workID && !$0.deleted }
        NavigationStack {
            List {
                Section { TextField("What is the book called?", text: $title) } header: { Text("Title") } footer: {
                    if let why = workID.flatMap({ shelf.refused[$0] }) { Text(why).foregroundStyle(.orange) }
                }
                Section {
                    ForEach(chosen) { b in
                        line(b).deleteDisabled(b.workID == workID)
                    }
                    .onMove { chosen.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { chosen.remove(atOffsets: $0) }
                    if chosen.isEmpty { Text("Tap the pieces below that belong together.").foregroundStyle(.secondary) }
                } header: { Text("In this order") } footer: {
                    if chosen.contains(where: { $0.commonsID != nil }) { Text(Self.publicNote) }
                }
                if !more.isEmpty {
                    Section("Add pieces") {
                        ForEach(more) { b in
                            Button { withAnimation { chosen.append(b) } } label: {
                                HStack { line(b); Spacer(); Image(systemName: "plus.circle").foregroundStyle(Color.accentColor) }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }
                if canTakeApart {
                    Section {
                        Button("Take the book apart", role: .destructive) { confirmApart = true }
                    } footer: { Text("Its pieces stay. They go back to where they were.") }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(workID == nil ? "New book" : "Edit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else {
                        Button("Save") { save(chosen.map(\.id)) }
                            .disabled(chosen.isEmpty || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .confirmationDialog("Take the book apart?", isPresented: $confirmApart, titleVisibility: .visible) {
                Button("Take it apart", role: .destructive) { save([]) }
            }
            .alert("Not saved", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(problem ?? "") }
        }
        .onAppear {
            guard let workID, chosen.isEmpty else { return }
            title = works.work(workID)?.title ?? ""
            chosen = works.blocks(in: workID)
        }
    }

    private func line(_ b: Block) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(b.title.isEmpty ? String(b.body.prefix(60)) : b.title)
            Text([b.label(workKind: works.work(b.workID)?.kind), b.workID == workID ? nil : works.work(b.workID).flatMap { $0.isCollection ? $0.title : nil }]
                .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func save(_ pieces: [String]) {
        saving = true
        Task {
            do {
                try await works.saveBook(workID, title: title, pieces: pieces)
                dismiss()
            } catch { problem = Self.explain(error.localizedDescription) }
            saving = false
        }
    }
}

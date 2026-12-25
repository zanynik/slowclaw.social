import SwiftUI
import UIKit

/// The open-model half of the Feed, on trial beside the works agent: after an entry is ready, this phone gathers
/// what belongs to it, asks the sealed model whether anything is worth making, has it written, and keeps the result
/// here. Nothing it makes is synced. It works only while the app is open, or for a moment after.
@MainActor
final class OpenWriter: ObservableObject {
    static let shared = OpenWriter()

    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "slowclaw.open.enabled")
            if enabled {
                if since == nil {
                    // Start with the last two days, so there is something to compare at once.
                    since = Date().addingTimeInterval(-2 * 86_400)
                    UserDefaults.standard.set(since!.timeIntervalSince1970, forKey: "slowclaw.open.since")
                }
                tries = [:]
                kick()
            } else { work?.cancel() }
        }
    }
    @Published private(set) var status: String?
    @Published private(set) var rewriting: Set<String> = []
    /// Entries written after this are read. The comparison counts from here, too.
    @Published private(set) var since: Date?
    /// How long each entry was when it was read, so that one that grows a lot is read again.
    @Published private(set) var read: [String: Int]
    private var tries: [String: Int] = [:]
    private var work: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: "slowclaw.open.enabled")
        since = (d.object(forKey: "slowclaw.open.since") as? Double).map(Date.init(timeIntervalSince1970:))
        read = d.dictionary(forKey: "slowclaw.open.read") as? [String: Int] ?? [:]
    }

    nonisolated static func shouldRead(_ j: Journal, since: Date, length: Int?) -> Bool {
        guard j.status == .ready, j.organized, !j.deleted, j.createdAt >= since,
              j.body.split(whereSeparator: \.isWhitespace).count >= 25 else { return false }
        return length.map { j.body.count > $0 + 400 } ?? true
    }

    private func next() -> Journal? {
        guard let since else { return nil }
        return Store.shared.visibleJournals.last {
            Self.shouldRead($0, since: since, length: read[$0.id]) && !AtlasStore.shared.needsMapping($0) && tries[$0.id, default: 0] < 3
        }
    }

    /// Reads what is new, one entry at a time. Safe to call at any moment.
    func kick() {
        guard enabled, work == nil, CloudSync.shared.signedIn, next() != nil else { return }
        work = Task {
            await holdingTheApp { await self.drain() }
            work = nil
        }
    }

    private func drain() async {
        while enabled, !Task.isCancelled, let j = next() {
            tries[j.id, default: 0] += 1
            status = "Reading an entry…"
            do {
                try await make(from: j)
                read[j.id] = j.body.count
                UserDefaults.standard.set(read, forKey: "slowclaw.open.read")
                status = nil
            } catch {
                guard !Task.isCancelled else { status = nil; return }
                status = error.localizedDescription
                if (error as? SealedAI.Problem)?.waits == true { tries[j.id] = 0 }
                return
            }
        }
    }

    /// iOS gives about half a minute after the app is left, enough for most entries. What does not finish is
    /// read again the next time.
    private func holdingTheApp(_ job: @escaping @MainActor () async -> Void) async {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "open model") {
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        await job()
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    // MARK: - Making

    private func make(from j: Journal) async throws {
        let works = WorksStore.shared
        let day = Date().addingTimeInterval(-86_400)
        let kinds = OpenKind.allCases.filter { k in
            works.blocks.filter { $0.workID == k.workID && $0.createdAt > day }.count < k.daily && (k != .clip || Self.hasRecording(j))
        }
        guard !kinds.isEmpty else { return }
        let material = await material(for: j)
        let first = try await SealedAI.shared.ask(rules: OpenPrompt.decide(kinds), material: material, effort: "high")
        guard let plans = OpenPrompt.plans(first, allowed: kinds) else { throw SealedAI.Problem(message: "The open model's answer could not be read.") }
        var made: [(OpenKind, OpenPrompt.Draft)] = []
        for plan in plans {
            let request = material + "\n\nMake this: \(plan.kind.rawValue). The thought: \(plan.point)"
            if let d = try await write(plan.kind, request: request, entry: j.body) { made.append((plan.kind, d)) }
        }
        // Saved together at the end, so that an interrupted entry leaves nothing half made.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted else { return }
        for (kind, d) in made { works.saveOpen(block(kind, d, id: Block.openPrefix + UUID().uuidString.lowercased(), journal: j.id), kind: kind) }
        VoiceClipStore.shared.prepareNewest()
    }

    /// Nil when two answers in a row were not usable: then the piece is left out.
    private func write(_ kind: OpenKind, request: String, entry: String) async throws -> OpenPrompt.Draft? {
        for _ in 0..<2 {
            let answer = try await SealedAI.shared.ask(rules: OpenPrompt.write(kind), material: request, effort: "high")
            if let d = OpenPrompt.draft(answer, kind: kind, entry: entry) { return d }
        }
        return nil
    }

    private func block(_ kind: OpenKind, _ d: OpenPrompt.Draft, id: String, journal: String) -> Block {
        let now = Date()
        let svg = kind == .card ? OpenCard.svg(d.body, mood: d.mood, seed: id + d.body).flatMap { SVGCheck.isSafe($0) ? $0 : nil } : nil
        return Block(id: id, workID: kind.workID, parentID: nil, position: now.timeIntervalSince1970, title: d.title,
                     stage: kind == .clip ? .video : svg != nil ? .image : .text, body: d.body, revisedAt: now, history: [],
                     image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [journal],
                     createdAt: now, updatedAt: now, deleted: false, svg: svg, video: nil,
                     clip: kind == .clip ? ClipSpec(journalID: journal, quotes: d.quotes, mood: d.mood) : nil)
    }

    /// A note on an open-model piece: it is changed right away, here.
    func rewrite(_ b: Block, note: String) {
        guard b.isOpen, let kind = OpenKind.allCases.first(where: { $0.workID == b.workID }), !rewriting.contains(b.id),
              let journal = b.journalIDs.first, let j = Store.shared.journal(journal), !j.deleted else { return }
        rewriting.insert(b.id)
        Task {
            await holdingTheApp {
                defer { self.rewriting.remove(b.id) }
                do {
                    let request = await self.material(for: j) + "\n\nThis \(kind.rawValue) was made from the entry:\n<current>\n\(b.title)\n\n\(b.body)\n</current>\nThe person asks for this change, so make it, and keep the rest as it is:\n<note>\n\(note)\n</note>"
                    guard let d = try await self.write(kind, request: request, entry: j.body) else {
                        throw SealedAI.Problem(message: "The change did not work out. Try saying it another way.")
                    }
                    var new = self.block(kind, d, id: b.id, journal: journal)
                    new.createdAt = b.createdAt
                    new.position = b.position
                    new.history = b.versions.suffix(30)
                    WorksStore.shared.saveOpen(new, kind: kind)
                    self.status = nil
                } catch { self.status = error.localizedDescription }
            }
        }
    }

    private static func hasRecording(_ j: Journal) -> Bool {
        ([j.audioPath].compactMap { $0 } + (j.moreAudio ?? [])).contains {
            AudioRecorder.absoluteURL(forMediaRelativePath: $0).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// The entry, the ideas it touches with where the thinking stands, a few earlier entries on them, and what the
    /// open model already made. Claude's pieces are left out, so that neither side copies the other.
    private func material(for j: Journal) async -> String {
        let atlas = AtlasStore.shared, store = Store.shared
        var ids = atlas.snippet(forJournal: j.id)?.pageIDs ?? []
        for c in await atlas.shortlist(for: j.body, limit: 3) where !ids.contains(c.page.id) { ids.append(c.page.id) }
        let pages = ids.prefix(4).compactMap { atlas.page($0) }
        var parts = ["<entry date=\"\(j.createdAt.formatted(.iso8601.year().month().day()))\">\n\(j.title)\n\n\(j.body.prefix(24_000))\n</entry>"]
        for p in pages {
            parts.append("<idea title=\"\(p.title)\">\n\(p.summary)\n\(p.thinking.map { "Where the thinking stands: " + $0 } ?? "")\n</idea>")
        }
        var earlier: [Journal] = []
        for p in pages {
            for s in atlas.path(of: p.id) {
                guard earlier.count < 5, let id = s.journalID, id != j.id, !earlier.contains(where: { $0.id == id }),
                      let e = store.journal(id), !e.deleted, e.createdAt < j.createdAt else { continue }
                earlier.append(e)
            }
        }
        for e in earlier { parts.append("<earlier-entry date=\"\(e.createdAt.formatted(.iso8601.year().month().day()))\">\n\(e.title)\n\n\(e.body.prefix(4000))\n</earlier-entry>") }
        let made = WorksStore.shared.blocks.filter { $0.isOpen && !$0.deleted }.sorted { $0.createdAt > $1.createdAt }.prefix(12)
        if !made.isEmpty {
            parts.append("<already-made>\n" + made.map { "- \($0.title): \($0.body.prefix(200))" }.joined(separator: "\n") + "\n</already-made>")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Comparison

    struct Tally: Equatable { var pieces = 0, up = 0, down = 0 }

    func tally(open: Bool, in works: WorksStore) -> Tally {
        guard let since else { return Tally() }
        let list = works.blocks.filter { $0.isOpen == open && !$0.deleted && !$0.isProposal && $0.createdAt >= since }
        return Tally(pieces: list.count, up: list.filter { works.thumb(for: $0.id) == .up }.count,
                     down: list.filter { works.thumb(for: $0.id) == .down }.count)
    }
}

/// In Settings: the switch, what leaves the phone, and the score so far.
struct OpenModelSection: View {
    @ObservedObject private var writer = OpenWriter.shared
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var cloud: CloudSync

    var body: some View {
        Section {
            Toggle("Make pieces with an open model, too", isOn: $writer.enabled).disabled(!cloud.signedIn && !writer.enabled)
            if writer.since != nil {
                row("Claude", writer.tally(open: false, in: works), PieceSource.claude)
                row(SealedAI.modelName, writer.tally(open: true, in: works), PieceSource.open)
            }
            if let s = writer.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Claude or open model")
        } footer: {
            Text("A trial beside your works agent, on the same entries. After you journal, this iPhone locks the entry, its ideas and a few earlier entries, and sends them to \(SealedAI.modelName) in a sealed machine at Tinfoil. The iPhone checks that machine first. SlowClaw's server passes the request on and cannot read it; it sees your account, the time, the size and the cost. The pieces stay on this iPhone. It works while SlowClaw is open, not every hour.")
        }
    }

    private func row(_ name: String, _ t: OpenWriter.Tally, _ source: PieceSource) -> some View {
        LabeledContent {
            Text("\(t.pieces) made · \(t.up) 👍 · \(t.down) 👎").font(.footnote)
        } label: {
            Label { Text(name) } icon: { Image(systemName: "circle.fill").foregroundStyle(source.colour) }
        }
    }
}

/// Who made a piece in the Feed, shown by the background and a word while the trial runs.
enum PieceSource {
    case claude, open
    var colour: Color { self == .claude ? .orange : .teal }
    var label: String { self == .claude ? "Claude" : "Open model" }
}

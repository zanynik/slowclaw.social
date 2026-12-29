import SwiftUI
import UIKit

/// The open-model half of the Feed, on trial beside the works agent: after an entry is ready, this phone gathers
/// what belongs to it, asks the open model whether anything is worth making, has it written, and keeps the result
/// here. Nothing it makes is synced. It works only while the app is open, or for a moment after.
/// On a phone-only account it is the only writer, and it also keeps the ideas: each entry first updates the map, and
/// pieces are then written with only the ideas the entry touches.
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
                titleTries = [:]
                titlesAfter = .distantPast
                kick()
            } else { work?.cancel() }
        }
    }
    @Published private(set) var status: String?
    @Published private(set) var working = false
    /// What the open model did not want to make, until the person takes the notice away.
    @Published var refused: OpenSafety.Refused?
    /// A question the last entry left open, to talk about next.
    @Published private(set) var question: String?
    @Published private(set) var rewriting: Set<String> = []
    /// Entries written after this are read. The comparison counts from here, too.
    @Published private(set) var since: Date?
    /// How long each entry was when it was read, so that one that grows a lot is read again.
    @Published private(set) var read: [String: Int]
    private var tries: [String: Int] = [:]
    /// Entries that got a title here once. One that the person takes away does not come back.
    private var titled: Set<String>
    private var titleTries: [String: Int] = [:]
    /// After a failed request, titles wait a little.
    private var titlesAfter = Date.distantPast
    /// Picture stories whose pictures are being drawn. They are in the Feed once that is done.
    private var stories: [OpenStory] = OpenStory.load() { didSet { OpenStory.save(stories) } }
    private var work: Task<Void, Never>?

    /// The open model keeps the idea map, not Apple Intelligence.
    var mapsIdeas: Bool { enabled && CloudSync.shared.phoneOnly }
    /// It finds things for Discover, also beside the works agent.
    var fillsDiscover: Bool { enabled && CloudSync.shared.signedIn }

    private init() {
        let d = UserDefaults.standard
        question = d.string(forKey: "slowclaw.open.question")
        enabled = d.bool(forKey: "slowclaw.open.enabled")
        since = (d.object(forKey: "slowclaw.open.since") as? Double).map(Date.init(timeIntervalSince1970:))
        read = d.dictionary(forKey: "slowclaw.open.read") as? [String: Int] ?? [:]
        titled = Set(d.stringArray(forKey: "slowclaw.open.titled") ?? [])
        rewriting = Set(stories.map(\.id))
    }

    nonisolated static func shouldRead(_ j: Journal, since: Date, length: Int?, words: Int = 25) -> Bool {
        guard j.status == .ready, j.organized, !j.deleted, j.createdAt >= since,
              j.body.split(whereSeparator: \.isWhitespace).count >= words else { return false }
        return length.map { j.body.count > $0 + 400 } ?? true
    }

    private func next() -> Journal? {
        guard let since else { return nil }
        return Store.shared.visibleJournals.last {
            Self.shouldRead($0, since: since, length: read[$0.id], words: mapsIdeas ? 12 : 25) && !AtlasStore.shared.needsMapping($0) && tries[$0.id, default: 0] < 3
        }
    }

    private func untitled() -> Journal? {
        guard let since, Date() >= titlesAfter else { return nil }
        return Store.shared.visibleJournals.last {
            OpenTitle.wanted($0, since: since) && !titled.contains($0.id) && titleTries[$0.id, default: 0] < 2
        }
    }

    /// Something short or new to do, which goes before drawing.
    private var hasEntry: Bool { untitled() != nil || next() != nil }

    /// Reads what is new, one entry at a time. Safe to call at any moment.
    func kick() {
        guard enabled, work == nil, CloudSync.shared.signedIn else { return }
        guard hasEntry || nextPicture() != nil || !stories.isEmpty else { OpenDiscover.shared.kick(); return }
        working = true
        work = Task {
            await holdingTheApp {
                // An entry that came in while pictures were drawn goes first.
                repeat {
                    await self.drain()
                    await self.drawPictures()
                    await self.drawStories()
                } while self.enabled && self.status == nil && self.hasEntry
                if self.enabled, self.status == nil { await BookShelf.shared.look() }
            }
            work = nil
            working = false
            OpenDiscover.shared.kick()
        }
    }

    private func drain() async {
        await nameEntries()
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
                if (error as? OpenModel.Problem)?.waits == true { tries[j.id] = 0 }
                return
            }
        }
    }

    /// Titles for entries that the phone could not name. An entry is fine without one, so a failure is not shown.
    private func nameEntries() async {
        while enabled, !Task.isCancelled, let j = untitled() {
            status = "Finding a title…"
            defer { status = nil }
            do {
                let reply = try await OpenModel.ask(rules: OpenTitle.rules, material: Self.entry(j), effort: "low")
                titleTries[j.id, default: 0] += 1
                // Changed, named or deleted meanwhile, or the open model turned off.
                guard enabled, let title = OpenTitle.clean(reply), let now = Store.shared.journal(j.id), !now.deleted,
                      now.body == j.body, now.title == j.title else { continue }
                titled.insert(j.id)
                UserDefaults.standard.set(Array(titled), forKey: "slowclaw.open.titled")
                Store.shared.updateJournal(j.id) { $0.title = title }
                if let named = Store.shared.journal(j.id) { AtlasStore.shared.titled(named, before: now) }
            } catch {
                titlesAfter = Date().addingTimeInterval(600)
                return
            }
        }
    }

    // MARK: - Pictures

    /// How often each version of a piece was tried, by id and time of writing.
    private var pictures: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "slowclaw.open.pictures") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "slowclaw.open.pictures") }
    }

    private static func pictureKey(_ b: Block) -> String { "\(b.id)@\(Int(b.revisedAt.timeIntervalSince1970))" }

    /// The newest piece of the last days that has no picture of the open model yet.
    private func nextPicture() -> Block? {
        let done = pictures, since = Date().addingTimeInterval(-3 * 86_400)
        return WorksStore.shared.feed.first { b in
            b.isOpen && b.clip == nil && b.slides == nil && !b.isIdea && b.revisedAt > since && done[Self.pictureKey(b), default: 0] < 2 && WorksStore.shared.thumb(for: b.id) != .down
        }
    }

    private func drawPictures() async {
        while enabled, !Task.isCancelled, !hasEntry, let b = nextPicture(), let kind = OpenKind(workID: b.workID), let rules = OpenDraw.rules(kind) {
            status = "Drawing a picture…"
            do {
                let reply = try await OpenModel.ask(rules: rules, material: "<piece>\n\(b.title)\n\n\(b.body)\n</piece>", effort: "low")
                if let drawing = OpenDraw.svg(reply, kind: kind), let svg = kind == .card ? OpenCard.svg(b.body, on: drawing) : drawing, SVGCheck.isSafe(svg) {
                    WorksStore.shared.setPicture(svg, on: b)
                    pictures[Self.pictureKey(b)] = 9
                } else {
                    pictures[Self.pictureKey(b), default: 0] += 1
                }
                status = nil
            } catch {
                // The piece is fine without it, so this is tried again another time.
                status = nil
                return
            }
        }
    }

    /// One drawing after the other. What is there stays, so a story goes on where it stopped when the app was left.
    private func drawStories() async {
        while enabled, !Task.isCancelled, !hasEntry, var s = stories.first {
            guard let j = Store.shared.journal(s.journalID), !j.deleted else { drop(s); continue }
            if !s.isDrawn {
                status = "Drawing picture \(s.drawn.count + 1) of \(s.words.count)…"
                do { s.take(try await OpenModel.ask(rules: OpenStory.drawing, material: s.request, effort: "low")) } catch {
                    // It goes on another time.
                    status = nil
                    return
                }
                status = nil
                // Turned off, or the account deleted, while it was drawn.
                guard enabled, let i = stories.firstIndex(where: { $0.id == s.id }) else { return }
                stories[i] = s
            }
            if s.isDrawn { finish(s) }
        }
    }

    private func drop(_ s: OpenStory) {
        stories.removeAll { $0.id == s.id }
        rewriting.remove(s.id)
    }

    private func finish(_ s: OpenStory) {
        defer { drop(s) }
        guard let kind = OpenKind(workID: s.workID), let all = s.pictures else { return }
        let old = WorksStore.shared.blocks.first { $0.id == s.id }
        // Taken away while its new version was drawn.
        guard old?.deleted != true else { return }
        var b = block(kind, .init(title: s.title, body: s.words.joined(separator: "\n\n"), mood: s.mood, quotes: []), id: s.id, workID: s.workID, journal: s.journalID)
        b.svg = all[0]
        b.slides = Array(all.dropFirst())
        b.stage = .image
        if let old { b.follow(old) }
        WorksStore.shared.saveOpen(b, kind: kind, idea: s.idea)
    }

    /// iOS gives about half a minute after the app is left, enough for most entries. What does not finish is
    /// read again the next time.
    func holdingTheApp(_ job: @escaping @MainActor () async -> Void) async {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "open model") {
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        await job()
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    // MARK: - Making

    /// The first step on a phone-only account: what the entry does to the ideas.
    private func updateIdeas(from j: Journal) async throws {
        let atlas = AtlasStore.shared
        guard mapsIdeas, !atlas.isMapped(j) else { return }
        status = "Connecting it to your ideas…"
        let material = Self.entry(j) + "\n\n" + (await atlas.outline(near: j.body))
        let reply = try await OpenModel.ask(rules: IdeaPrompt.rules, material: material, effort: "high")
        guard let answer = IdeaPrompt.answer(reply) else { throw OpenModel.Problem(message: "The open model's answer could not be read.") }
        // The entry may have been edited or deleted meanwhile.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted, now.updatedAt == j.updatedAt else { return }
        atlas.apply(answer, to: j)
        ask(answer.question)
    }

    func ask(_ text: String?) {
        question = text.flatMap { $0.isEmpty ? nil : $0 }
        UserDefaults.standard.set(question, forKey: "slowclaw.open.question")
    }

    private func make(from j: Journal) async throws {
        try await updateIdeas(from: j)
        let works = WorksStore.shared
        let kinds = OpenKind.allCases.filter { mayMake($0) && ($0 != .clip || Self.hasRecording(j)) }
        guard !kinds.isEmpty else { return }
        let material = await material(for: j)
        status = "Deciding what to make…"
        let new = mapsIdeas && works.blocks.filter { $0.isOpen && !$0.deleted }.count < 3
        let first = try await OpenModel.ask(rules: OpenPrompt.decide(kinds, new: new), material: material, effort: "high")
        if let reason = OpenSafety.declined(first) { refused = .init(reason: reason); return }
        guard let plans = OpenPrompt.plans(first, allowed: kinds) else { throw OpenModel.Problem(message: "The open model's answer could not be read.") }
        var made: [(OpenKind, OpenPrompt.Draft)] = []
        for plan in plans {
            status = plan.kind.doing
            let request = material + "\n\nMake this: \(plan.kind.rawValue). The thought: \(plan.point)"
            do {
                if let d = try await write(plan.kind, request: request, entry: j.body) { made.append((plan.kind, d)) }
            } catch let no as OpenSafety.Refused { refused = no }
        }
        status = "Checking it…"
        let blocked = try await OpenSafety.check(made.map(\.1.checked))
        if let reason = blocked.values.first { refused = .init(reason: reason) }
        made = made.enumerated().filter { blocked[$0.offset] == nil }.map(\.element)
        // Saved together at the end, so that an interrupted entry leaves nothing half made.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted else { return }
        let idea = mapsIdeas ? AtlasStore.shared.snippet(forJournal: j.id)?.pageIDs.first : nil
        for (kind, d) in made {
            let id = Block.openPrefix + UUID().uuidString.lowercased()
            if let plan = d.plan {
                stories.append(OpenStory(id: id, workID: kind.workID(idea: idea), idea: idea, journalID: j.id, title: d.title, words: d.quotes, mood: d.mood, world: plan.world, scenes: plan.scenes))
            } else { works.saveOpen(block(kind, d, id: id, workID: kind.workID(idea: idea), journal: j.id), kind: kind, idea: idea) }
        }
        VoiceClipStore.shared.prepareNewest()
    }

    private func mayMake(_ kind: OpenKind) -> Bool {
        let since = Date().addingTimeInterval(-kind.limit.days * 86_400)
        let blocks = WorksStore.shared.blocks
        let made = blocks.filter { $0.isOpen && $0.createdAt > since && OpenKind(workID: $0.workID) == kind }.count
        // A change to a story that is in the Feed is no new one.
        let waiting = stories.filter { s in OpenKind(workID: s.workID) == kind && !blocks.contains { $0.id == s.id } }.count
        return made + waiting < kind.limit.count
    }

    /// Nil when two answers in a row were not usable: then the piece is left out.
    private func write(_ kind: OpenKind, request: String, entry: String) async throws -> OpenPrompt.Draft? {
        for _ in 0..<2 {
            let answer = try await OpenModel.ask(rules: OpenPrompt.write(kind), material: request, effort: "high")
            if let reason = OpenSafety.declined(answer) { throw OpenSafety.Refused(reason: reason) }
            if let d = OpenPrompt.draft(answer, kind: kind, entry: entry) { return d }
        }
        return nil
    }

    private func block(_ kind: OpenKind, _ d: OpenPrompt.Draft, id: String, workID: String, journal: String) -> Block {
        let now = Date()
        let svg = kind == .card ? OpenCard.svg(d.body, mood: d.mood, seed: id + d.body).flatMap { SVGCheck.isSafe($0) ? $0 : nil } : nil
        return Block(id: id, workID: workID, parentID: nil, position: now.timeIntervalSince1970, title: d.title,
                     stage: kind == .clip ? .video : svg != nil ? .image : .text, body: d.body, revisedAt: now, history: [],
                     image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [journal],
                     createdAt: now, updatedAt: now, deleted: false, svg: svg, video: nil,
                     clip: kind == .clip ? ClipSpec(journalID: journal, quotes: d.quotes, mood: d.mood) : nil)
    }

    /// A note on an open-model piece: it is changed right away, here.
    func rewrite(_ b: Block, note: String) {
        if b.isBookIdea {
            guard rewriting.insert(b.id).inserted else { return }
            Task {
                await holdingTheApp {
                    do { try await BookShelf.shared.rework(b, note: note); self.status = nil } catch { self.failed(error) }
                }
                rewriting.remove(b.id)
            }
            return
        }
        guard b.isOpen, let kind = OpenKind(workID: b.workID), !rewriting.contains(b.id),
              let journal = b.journalIDs.first, let j = Store.shared.journal(journal), !j.deleted else { return }
        rewriting.insert(b.id)
        Task {
            await holdingTheApp {
                // A picture story is changed once its new pictures are drawn.
                defer { if !self.stories.contains(where: { $0.id == b.id }) { self.rewriting.remove(b.id) } }
                do {
                    try await OpenSafety.allow(note: note)
                    let request = await self.material(for: j) + "\n\nThis \(kind.rawValue) was made from the entry:\n<current>\n\(b.title)\n\n\(b.body)\n</current>\nThe person asks for this change, so make it, and keep the rest as it is:\n<note>\n\(note)\n</note>"
                    guard let d = try await self.write(kind, request: request, entry: j.body) else {
                        throw OpenModel.Problem(message: "The change did not work out. Try saying it another way.")
                    }
                    if let reason = try await OpenSafety.check([d.checked])[0] { throw OpenSafety.Refused(reason: reason, note: true) }
                    if let plan = d.plan {
                        self.stories.append(OpenStory(id: b.id, workID: b.workID, idea: nil, journalID: journal, title: d.title, words: d.quotes, mood: d.mood, world: plan.world, scenes: plan.scenes))
                        self.status = nil
                        return
                    }
                    var new = self.block(kind, d, id: b.id, workID: b.workID, journal: journal)
                    new.follow(b)
                    // Until the changed words have a picture of their own.
                    if new.svg == nil, let svg = b.svg { new.svg = svg; new.stage = .image }
                    WorksStore.shared.saveOpen(new, kind: kind)
                    self.status = nil
                } catch { self.failed(error) }
            }
            kick()
        }
    }

    /// A change that a comment asked for was not made.
    private func failed(_ error: Error) {
        guard let no = error as? OpenSafety.Refused else { status = error.localizedDescription; return }
        status = nil
        refused = .init(reason: no.reason, note: true)
    }

    private static func hasRecording(_ j: Journal) -> Bool {
        ([j.audioPath].compactMap { $0 } + (j.moreAudio ?? [])).contains {
            AudioRecorder.absoluteURL(forMediaRelativePath: $0).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    private static func entry(_ j: Journal) -> String {
        "<entry date=\"\(j.createdAt.formatted(.iso8601.year().month().day()))\">\n\(j.title)\n\n\(j.body.prefix(24_000))\n</entry>"
            + (j.about.map { "\n\n" + $0.forModel } ?? "")
    }

    /// The entry, the ideas it touches with where the thinking stands, a few earlier entries on them, and what the
    /// open model already made. Claude's pieces are left out, so that neither side copies the other.
    private func material(for j: Journal) async -> String {
        let atlas = AtlasStore.shared, store = Store.shared
        var ids = atlas.snippet(forJournal: j.id)?.pageIDs ?? []
        // The open model has already said which ideas the entry moves; otherwise the nearest ones come along.
        if !mapsIdeas || ids.isEmpty { for c in await atlas.shortlist(for: j.body, limit: 3) where !ids.contains(c.page.id) { ids.append(c.page.id) } }
        let pages = ids.prefix(4).compactMap { atlas.page($0) }
        var parts = [Self.entry(j)]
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
        let works = WorksStore.shared
        let made = works.blocks.filter { $0.isOpen && !$0.deleted }.sorted { $0.createdAt > $1.createdAt }
        // The newest, and older ones that were liked or disliked.
        let told = made.prefix(12) + made.dropFirst(12).filter { works.thumb(on: $0) != nil }.prefix(12)
        let waiting = stories.map { "- \($0.title): \($0.words.joined(separator: " ").prefix(200))" }
        let list = waiting + told.map { "- \($0.title)\(works.verdict(on: $0)): \($0.body.prefix(200))" }
        if !list.isEmpty {
            parts.append("<already-made>\n" + list.joined(separator: "\n") + "\n</already-made>")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Comparison

    struct Tally: Equatable { var pieces = 0, up = 0, down = 0 }

    func tally(open: Bool, in works: WorksStore) -> Tally {
        guard let since else { return Tally() }
        let list = works.blocks.filter { $0.isOpen == open && !$0.deleted && !$0.isIdea && $0.createdAt >= since }
        return Tally(pieces: list.count, up: list.filter { works.thumb(for: $0.id) == .up }.count,
                     down: list.filter { works.thumb(for: $0.id) == .down }.count)
    }
}

private extension Block {
    /// Takes the place of an earlier version.
    mutating func follow(_ old: Block) {
        createdAt = old.createdAt
        position = old.position
        history = old.versions.suffix(30)
        // The public copy stays as it was until the next tap on Publish.
        commonsID = old.commonsID
        doneAt = old.doneAt
    }
}

/// In Settings: the switch, what leaves the phone, and the score so far.
struct OpenModelSection: View {
    @ObservedObject private var writer = OpenWriter.shared
    @AppStorage(OpenModel.privateKey) private var privateAI = false
    @EnvironmentObject private var works: WorksStore
    @EnvironmentObject private var cloud: CloudSync

    var body: some View {
        Section {
            Toggle("Make pieces with an open model, too", isOn: $writer.enabled).disabled(!cloud.signedIn && !writer.enabled)
            Toggle("Private AI", isOn: $privateAI)
            if writer.since != nil {
                row("Claude", writer.tally(open: false, in: works), PieceSource.claude)
                row(OpenModel.name, writer.tally(open: true, in: works), PieceSource.open)
            }
            if let s = writer.status { Text(s).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Claude or open model")
        } footer: {
            Text("A trial beside your works agent, on the same entries. After you journal, this iPhone sends the entry, its ideas and a few earlier entries, also to find a title when the iPhone has none, \(OpenModel.handling(privateAI ? .sealed : .hosted)) The pieces stay on this iPhone. It works while SlowClaw is open, not every hour. For Discover it chooses with your ideas and with what you said about earlier cards; a web search holds only general subjects.")
        }
    }

    private func row(_ name: String, _ t: OpenWriter.Tally, _ source: PieceSource) -> some View {
        LabeledContent {
            Text("\(t.pieces) made · \(t.up) liked · \(t.down) disliked").font(.footnote)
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

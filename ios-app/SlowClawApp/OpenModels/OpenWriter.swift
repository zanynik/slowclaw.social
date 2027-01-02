import SwiftUI
import UIKit

/// Fills the Feed, the same way on every account. After an entry is ready, this phone lets the open model update the
/// ideas from it, asks whether an older piece has to change and whether anything new is worth making, has it written, and
/// keeps the result here. Pieces are written with only the ideas the entry touches, and never synced. Every few
/// hours it also looks back at older ideas (`OpenQuiet`). It works while the app is open, for a moment after, and when iOS wakes it (`BackgroundLook`).
@MainActor
final class OpenWriter: ObservableObject {
    static let shared = OpenWriter()

    @Published var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            UserDefaults.standard.set(enabled, forKey: "slowclaw.open.enabled")
            if enabled {
                if since == nil {
                    // Start with the last two days, so there is something to see at once.
                    since = Date().addingTimeInterval(-2 * 86_400)
                    UserDefaults.standard.set(since!.timeIntervalSince1970, forKey: "slowclaw.open.since")
                }
                tries = [:]
                titleTries = [:]
                titlesAfter = .distantPast
                kick()
            } else {
                work?.cancel()
                settleTodos()
            }
        }
    }
    @Published private(set) var status: String?
    @Published private(set) var working = false
    /// What the open model did not want to make, until the person takes the notice away.
    @Published var refused: OpenSafety.Refused?
    /// A question the last entry left open, to talk about next.
    @Published private(set) var question: String?
    @Published private(set) var rewriting: Set<String> = []
    /// Entries written after this are read.
    @Published private(set) var since: Date?
    /// How long each entry was when it was read, so that one that grows a lot is read again.
    @Published private(set) var read: [String: Int]
    private var tries: [String: Int] = [:]
    /// Entries that got a title here once. One that the person takes away does not come back.
    private var titled: Set<String>
    private var titleTries: [String: Int] = [:]
    /// After a failed request, titles wait a little.
    private var titlesAfter = Date.distantPast
    private var todoTries: [String: Int] = [:]
    private var todosAfter = Date.distantPast
    /// Picture stories whose pictures are being drawn. They are in the Feed once that is done.
    private var stories: [OpenStory] = OpenStory.load() { didSet { OpenStory.save(stories) } }
    private var work: Task<Void, Never>?

    /// The open model keeps the idea map, not Apple Intelligence.
    var mapsIdeas: Bool { enabled && CloudSync.shared.signedIn }
    /// It finds things for Discover.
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

    /// An imported recording is read however old it is, unless it was `linked` to ideas before the Feed began.
    nonisolated static func shouldRead(_ j: Journal, since: Date, length: Int?, words: Int = 25, linked: Bool = false) -> Bool {
        guard j.status == .ready, j.organized, !j.deleted, j.createdAt >= since || (j.isImported && !linked),
              j.body.split(whereSeparator: \.isWhitespace).count >= words else { return false }
        return length.map { j.body.count > $0 + 400 } ?? true
    }

    private func next() -> Journal? {
        guard let since else { return nil }
        let atlas = AtlasStore.shared
        let waiting = Store.shared.visibleJournals.filter {
            Self.shouldRead($0, since: since, length: read[$0.id], words: mapsIdeas ? 12 : 25, linked: atlas.snippet(forJournal: $0.id) != nil && !atlas.isMapped($0))
                && !atlas.needsMapping($0) && tries[$0.id, default: 0] < 3
        }
        // What was just said goes before old recordings, which can come many at once.
        return waiting.last { !$0.isOld() } ?? waiting.last
    }

    private func untitled() -> Journal? {
        guard let since, Date() >= titlesAfter else { return nil }
        return Store.shared.visibleJournals.last {
            OpenTitle.wanted($0, since: since) && !titled.contains($0.id) && titleTries[$0.id, default: 0] < 2
        }
    }

    /// Something short or new to do, which goes before drawing.
    private var hasEntry: Bool { untitled() != nil || nextTodos() != nil || next() != nil }

    /// Reads what is new, one entry at a time. Safe to call at any moment.
    func kick() {
        guard enabled, work == nil, CloudSync.shared.signedIn else { return }
        guard hasEntry || nextPicture() != nil || !stories.isEmpty || quietIsDue() else {
            if !inBackground { OpenDiscover.shared.kick() }
            return
        }
        working = true
        work = Task {
            await holdingTheApp {
                // An entry that came in while pictures were drawn goes first.
                repeat {
                    await self.drain()
                    await self.drawPictures()
                    await self.drawStories()
                } while self.enabled && self.status == nil && self.hasEntry
                if self.enabled, !Task.isCancelled, self.status == nil, !self.hasEntry, self.quietIsDue(), await self.lookBack() {
                    await self.drawPictures()
                    await self.drawStories()
                }
                if self.enabled, !Task.isCancelled, self.status == nil { await BookShelf.shared.look() }
            }
            work = nil
            working = false
            // It may have finished after the app was left.
            DailyNote.shared.plan()
            if !inBackground || UIApplication.shared.applicationState == .active { OpenDiscover.shared.kick() }
        }
    }

    /// Set while iOS lets the app work without being open. Discover waits then, as its searches of the web must not be cut off halfway.
    private var inBackground = false

    /// The same work as when the app is opened. Cancelled when iOS wants its time back; what is not finished goes on another time.
    func workInBackground() async {
        inBackground = true
        defer { inBackground = false }
        kick()
        await withTaskCancellationHandler { _ = await work?.value } onCancel: { Task { @MainActor in self.work?.cancel() } }
    }

    private func drain() async {
        await nameEntries()
        await findTodos()
        while enabled, !Task.isCancelled, let j = next() {
            tries[j.id, default: 0] += 1
            status = "Reading an entry…"
            do {
                try await make(from: j)
                read[j.id] = j.body.count
                Self.setDate(Date(), "entry-at")
                OpenDiscover.shared.heard(j)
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

    // MARK: - To-dos

    /// Without Apple Intelligence the open model finds the to-dos, and the phone's simple rules only step in when it cannot.
    var findsTodos: Bool { enabled && CloudSync.shared.signedIn && !OnDeviceAI.isAvailable }

    /// How long each entry was when it was read for to-dos.
    private var todosRead: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "slowclaw.open.todos.read") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "slowclaw.open.todos.read") }
    }

    /// Entries from before this existed were read by the rules. The last two days are read again, not more, or the list would fill up at once.
    private var todosSince: Date {
        if let d = Self.date("todos.since") { return d }
        let start = Date().addingTimeInterval(-2 * 86_400)
        Self.setDate(start, "todos.since")
        return start
    }

    private func nextTodos() -> Journal? {
        guard findsTodos, Date() >= todosAfter else { return nil }
        let since = todosSince, done = todosRead, now = Date()
        return Store.shared.visibleJournals.last { OpenTodos.wanted($0, since: since, now: now, length: done[$0.id]) }
    }

    private func findTodos() async {
        while enabled, !Task.isCancelled, let j = nextTodos() {
            status = "Looking for to-dos…"
            defer { status = nil }
            do {
                let reply = try await OpenModel.ask(rules: OpenTodos.rules, material: OpenTodos.day(j.createdAt) + Self.entry(j) + OpenTodos.known(Store.shared.items, journal: j.id), effort: "low")
                guard enabled, let now = Store.shared.journal(j.id), !now.deleted else { continue }
                if let found = OpenTodos.answer(reply) {
                    for text in found { Store.shared.addTodo(text, journalID: j.id) }
                } else {
                    todoTries[j.id, default: 0] += 1
                    guard todoTries[j.id, default: 0] >= 2 else { continue }
                    simpleTodos(j)
                }
                todosRead[j.id] = j.body.count
            } catch {
                guard !Task.isCancelled else { return }
                // Not today: the rules find the plain ones. Otherwise it is tried again soon, for example without a connection.
                if (error as? OpenModel.Problem)?.waits == true {
                    simpleTodos(j)
                    todosRead[j.id] = j.body.count
                }
                todosAfter = Date().addingTimeInterval(600)
                return
            }
        }
    }

    private func simpleTodos(_ j: Journal) {
        for text in BasicCleanup.todoSentences(in: j.body) { Store.shared.addTodo(text, journalID: j.id) }
    }

    /// The open model is turned off: entries that still waited for it get the simple rules.
    private func settleTodos() {
        guard !OnDeviceAI.isAvailable, CloudSync.shared.signedIn else { return }
        let since = todosSince, done = todosRead, now = Date()
        for j in Store.shared.visibleJournals where OpenTodos.wanted(j, since: since, now: now, length: done[j.id]) {
            simpleTodos(j)
            todosRead[j.id] = j.body.count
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
                if let drawing = OpenDraw.svg(reply, kind: kind), let svg = kind == .card ? OpenCard.svg(b.body, about: b.title, on: drawing) : drawing, SVGCheck.isSafe(svg) {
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
            if !s.isDone {
                status = s.isDrawn ? "Reading it aloud…" : "\(s.look == nil ? "Drawing" : "Painting") picture \(s.drawn.count + 1) of \(s.words.count)…"
                do {
                    if s.isDrawn {
                        s.spoken = try await OpenModel.speak(s.words, voice: s.voice ?? "af_heart").map { try MadeFiles.save($0, .voice) }
                    } else if s.look != nil {
                        s.painted(try MadeFiles.save(try await OpenModel.paint(s.painting, like: s.example), .picture))
                    } else {
                        s.take(try await OpenModel.ask(rules: OpenStory.drawing, material: s.request, effort: "low"))
                    }
                } catch let no as OpenModel.Cannot {
                    // Without a voice there is nothing to tell.
                    if s.isDrawn { drop(s); status = nil; continue }
                    s.notPainted(giveUp: no == .notHere)
                } catch {
                    // It goes on another time.
                    status = nil
                    return
                }
                status = nil
                // Turned off, or the account deleted, while it was drawn.
                guard enabled, let i = stories.firstIndex(where: { $0.id == s.id }) else { return }
                stories[i] = s
            }
            if s.isDone { finish(s) }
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
        b.stage = s.isTold ? .video : .image
        b.look = s.look
        b.mood = s.mood
        if s.isTold { b.clip = ClipSpec(journalID: s.journalID, quotes: s.words, mood: s.mood, spoken: s.spoken) }
        b.adds = s.adds ?? old?.adds
        if let old { b.follow(old) }
        WorksStore.shared.saveOpen(b, kind: kind, idea: s.idea)
        if old == nil, let book = s.book { BookShelf.shared.add(s.id, to: book, missing: s.missing ?? "") }
        if s.isTold { VoiceClipStore.shared.prepareNewest() }
        tidy()
    }

    /// Files of pieces that are gone, or have newer pictures.
    private func tidy() {
        let blocks = WorksStore.shared.blocks.filter { !$0.deleted } + PublishQueue.shared.jobs.map(\.block)
        let pictures = blocks.flatMap(\.pictures) + stories.flatMap(\.drawn)
        let voices = blocks.flatMap { $0.clip?.spoken ?? [] } + stories.flatMap { $0.spoken ?? [] }
        MadeFiles.tidy(keeping: Set(pictures.flatMap { MadeFiles.names(in: $0) } + voices))
    }

    /// What the next story can be painted in. Nothing with Private AI, or without a yes to the painter: then it is drawn. `taken`: looks of stories that are not saved yet.
    private func looks(also taken: [String] = []) -> [PictureLook] {
        guard OpenModel.mayPaint else { return [] }
        let made = WorksStore.shared.blocks.filter { !$0.deleted && $0.look != nil }.sorted { $0.createdAt > $1.createdAt }
            .map { (look: $0.look ?? "", disliked: WorksStore.shared.thumb(on: $0) == .down) }
        let waiting = (Array(taken.reversed()) + stories.compactMap(\.look).reversed()).map { (look: $0, disliked: false) }
        return PictureLook.offer(after: waiting + made)
    }

    /// A story as it waits for its pictures. `text`: what it is about, in the language of the person.
    private func story(_ kind: OpenKind, _ d: OpenPrompt.Draft, _ plan: OpenStory.Plan, id: String, workID: String, idea: String?, journal: String, text: String) -> OpenStory {
        OpenStory(id: id, workID: workID, idea: idea, journalID: journal, title: d.title, words: d.quotes, mood: d.mood, world: plan.world, scenes: plan.scenes,
                  look: plan.look, voice: kind == .told ? OpenModel.voice(for: text) : nil)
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

    /// Where the thinking on each idea stood before the entry that is read now: the update takes the entry in, and then it would look as if nothing in it was new.
    private var before: (entry: String, thinking: [String: String])?

    /// What is going on that this entry may move: the ideas it touches, without what it has just added to them, and the collections that grow.
    private func going(_ pages: [AtlasPage], for j: Journal) -> OpenGoing {
        let atlas = AtlasStore.shared, works = WorksStore.shared
        let ideas = pages.map { p in
            let said = atlas.path(of: p.id).filter { $0.journalID != j.id }
            return OpenGoing.Item(kind: .idea, id: p.id, title: p.title, summary: p.summary, isNew: said.isEmpty && p.createdAt > j.createdAt,
                                  held: before?.entry == j.id ? before?.thinking[p.id] : nil,
                                  parts: said.prefix(6).map { "\($0.at.formatted(.iso8601.year().month().day())): \($0.text)" })
        }
        let books = BookShelf.shared.books().prefix(12).map { w in
            OpenGoing.Item(kind: w.kind == "essay" ? .series : .book, id: w.id, title: w.title, summary: w.summary, parts: Array(works.blocks(in: w.id).map(\.title).suffix(20)), gaps: w.gaps)
        }
        return OpenGoing(items: ideas + books)
    }

    /// The first step: what the entry does to the ideas.
    private func updateIdeas(from j: Journal) async throws {
        let atlas = AtlasStore.shared
        guard mapsIdeas, !atlas.isMapped(j) else { return }
        status = "Connecting it to your ideas…"
        let material = Self.entry(j) + Self.age(j) + "\n\n" + (await atlas.outline(near: j.body))
        let reply = try await OpenModel.ask(rules: IdeaPrompt.rules, material: material, effort: "high")
        guard let answer = IdeaPrompt.answer(reply) else { throw OpenModel.Problem(message: "The open model's answer could not be read.") }
        // The entry may have been edited or deleted meanwhile.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted, now.updatedAt == j.updatedAt else { return }
        before = (j.id, Dictionary(uniqueKeysWithValues: atlas.visiblePages.compactMap { p in p.thinking.map { (p.id, $0) } }))
        atlas.apply(answer, to: j)
        // An old recording takes no newer question away.
        if !j.isOld() || question == nil { ask(answer.question) }
    }

    func ask(_ text: String?) {
        question = text.flatMap { $0.isEmpty ? nil : $0 }
        if let question { UserDefaults.standard.set(Array((asked + [question]).suffix(20)), forKey: "slowclaw.open.asked") }
        UserDefaults.standard.set(question, forKey: "slowclaw.open.question")
    }

    private func make(from j: Journal) async throws {
        try await updateIdeas(from: j)
        try await renew(from: j)
        let works = WorksStore.shared
        let kinds = OpenKind.allCases.filter { mayMake($0) && ($0 != .clip || Self.hasRecording(j)) && ($0 != .told || Self.canTell(j.body)) }
        guard !kinds.isEmpty else { return }
        let material = await material(for: j)
        let going = going(await pages(for: j), for: j)
        status = "Deciding what to make…"
        let new = works.blocks.filter { !$0.deleted && !$0.isIdea }.count < 3
        let first = try await OpenModel.ask(rules: OpenPrompt.decide(kinds, new: new), material: await self.material(for: j, going: going), effort: "high")
        if let reason = OpenSafety.declined(first) { refused = .init(reason: reason); return }
        guard let plans = OpenPrompt.plans(first, allowed: kinds, going: going.items.count) else { throw OpenModel.Problem(message: "The open model's answer could not be read.") }
        var made: [(OpenPrompt.Plan, OpenPrompt.Draft)] = []
        for plan in plans.prefix(OpenPrompt.most(from: j.body)) {
            status = plan.kind.doing
            let request = material + "\n\n" + plan.wish + going.wish(plan)
            do {
                let looks = looks(also: made.compactMap { $0.1.plan?.look })
                guard let first = try await write(plan.kind, request: request, entry: j.body, looks: looks) else { continue }
                status = "Reading it once more…"
                let d = try await OpenEditor.read(first, plan.kind, said: Self.entry(j) + going.known(plan), lenient: new && made.isEmpty) {
                    try await self.write(plan.kind, request: request + $0, entry: j.body, looks: looks)
                }
                if let d { made.append((plan, d)) }
            } catch let no as OpenSafety.Refused { refused = no }
        }
        status = "Checking it…"
        let blocked = try await OpenSafety.check(made.map { [$0.1.checked, $0.0.adds, $0.0.missing].filter { !$0.isEmpty }.joined(separator: "\n\n") })
        if let reason = blocked.values.first { refused = .init(reason: reason) }
        made = made.enumerated().filter { blocked[$0.offset] == nil }.map(\.element)
        // Saved together at the end, so that an interrupted entry leaves nothing half made.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted else { return }
        let linked = mapsIdeas ? AtlasStore.shared.snippet(forJournal: j.id)?.pageIDs ?? [] : []
        for (plan, d) in made {
            let id = Block.openPrefix + UUID().uuidString.lowercased(), kind = plan.kind
            let place = plan.moves.map { going.items[$0] }
            let book = place.flatMap { $0.kind == .idea ? nil : $0.id }
            // It lies under the idea that it moves. One that was only near is not that.
            let idea = place.flatMap { linked.contains($0.id) ? $0.id : nil } ?? linked.first
            var adds: String? = plan.adds.isEmpty || (book == nil && idea != place?.id) ? nil : plan.adds
            if book == nil, going.items.contains(where: { $0.isNew && $0.id == idea }) { adds = "new topic" }
            if let pictures = d.plan {
                var s = story(kind, d, pictures, id: id, workID: kind.workID(idea: idea), idea: idea, journal: j.id, text: j.body)
                (s.adds, s.book, s.missing) = (adds, book, plan.missing)
                stories.append(s)
            } else {
                var b = block(kind, d, id: id, workID: kind.workID(idea: idea), journal: j.id)
                b.adds = adds
                works.saveOpen(b, kind: kind, idea: idea)
                if let book { BookShelf.shared.add(id, to: book, missing: plan.missing) }
            }
        }
        VoiceClipStore.shared.prepareNewest()
    }

    private var renewals: [Date] {
        get { (UserDefaults.standard.array(forKey: "slowclaw.open.renewals") as? [Double] ?? []).map(Date.init(timeIntervalSince1970:)) }
        set { UserDefaults.standard.set(newValue.suffix(OpenRenewal.perDay).map(\.timeIntervalSince1970), forKey: "slowclaw.open.renewals") }
    }

    /// The second step: an older piece that this entry really changes. It then names the entry, so it is not asked about twice.
    private func renew(from j: Journal) async throws {
        let atlas = AtlasStore.shared, works = WorksStore.shared
        guard OpenRenewal.mayRenew(renewals, now: Date()), let ideas = atlas.snippet(forJournal: j.id)?.pageIDs else { return }
        let steps = Set(ideas.flatMap { atlas.path(of: $0) }.compactMap(\.journalID)).subtracting([j.id])
        let pieces = OpenRenewal.candidates(works.blocks, entry: j, steps: steps) { works.thumb(on: $0) == .down || rewriting.contains($0.id) }
        guard !pieces.isEmpty else { return }
        status = "Looking at older pieces…"
        let request = await material(for: j) + "\n\n" + OpenRenewal.material(pieces, verdict: { works.verdict(on: $0) })
        let reply = try await OpenModel.ask(rules: OpenRenewal.rules, material: request, effort: "high")
        // Declined or blocked: the piece stays as it was.
        guard OpenSafety.declined(reply) == nil, let (old, draft) = OpenRenewal.answer(reply, pieces: pieces), let kind = OpenKind(workID: old.workID),
              try await OpenSafety.check([draft.checked]).isEmpty else { return }
        // Changed, turned down or taken away meanwhile, or the entry deleted.
        guard enabled, let now = Store.shared.journal(j.id), !now.deleted,
              let there = works.blocks.first(where: { $0.id == old.id }), !there.deleted, there.revisedAt == old.revisedAt,
              works.thumb(on: there) != .down, !rewriting.contains(old.id) else { return }
        var new = block(kind, draft, id: old.id, workID: old.workID, journal: j.id)
        new.follow(there)
        // Until the changed words have a picture of their own.
        if let svg = there.svg { new.svg = svg; new.stage = .image }
        works.saveOpen(new, kind: kind)
        renewals.append(Date())
    }

    // MARK: - Looking back

    private static func date(_ key: String) -> Date? { (UserDefaults.standard.object(forKey: "slowclaw.open." + key) as? Double).map(Date.init(timeIntervalSince1970:)) }
    private static func setDate(_ d: Date, _ key: String) { UserDefaults.standard.set(d.timeIntervalSince1970, forKey: "slowclaw.open." + key) }

    /// Questions that were asked before, so that none comes twice.
    private var asked: [String] { UserDefaults.standard.stringArray(forKey: "slowclaw.open.asked") ?? [] }

    /// When looks without a new entry brought something.
    private var extras: [Date] {
        get { (UserDefaults.standard.array(forKey: "slowclaw.open.quiet.made") as? [Double] ?? []).map(Date.init(timeIntervalSince1970:)) }
        set { UserDefaults.standard.set(newValue.suffix(OpenQuiet.perDay).map(\.timeIntervalSince1970), forKey: "slowclaw.open.quiet.made") }
    }

    /// When each idea had its last look.
    private var lookedAt: [String: Date] {
        get { (UserDefaults.standard.dictionary(forKey: "slowclaw.open.quiet.ideas") as? [String: Double] ?? [:]).mapValues(Date.init(timeIntervalSince1970:)) }
        set { UserDefaults.standard.set(newValue.mapValues(\.timeIntervalSince1970), forKey: "slowclaw.open.quiet.ideas") }
    }

    /// The entries behind an idea, newest first. Entries of the last hours were read a moment ago and are left out.
    private func entries(on page: String) -> [Journal] {
        let before = Date().addingTimeInterval(-86_400)
        var seen: Set<String> = []
        return AtlasStore.shared.path(of: page).compactMap(\.journalID).filter { seen.insert($0).inserted }
            .compactMap { Store.shared.journal($0) }.filter { !$0.deleted && $0.status == .ready && $0.createdAt < before }
    }

    private func turn() -> [String] {
        let ideas = AtlasStore.shared.visiblePages.map { p in
            let e = entries(on: p.id)
            return OpenQuiet.Idea(id: p.id, entries: e.count, newest: e.first?.createdAt ?? .distantPast)
        }
        return OpenQuiet.turn(ideas, looked: lookedAt, now: Date())
    }

    private func quietIsDue() -> Bool {
        mapsIdeas && since != nil && OpenQuiet.isDue(now: Date(), looked: Self.date("quiet.looked"), tried: Self.date("quiet.tried"), entry: Self.date("entry-at"), made: extras) && !turn().isEmpty
    }

    /// Looks through a few older ideas and brings at most one thing. True when a piece came of it. Nobody asked for it, so a failure is not shown.
    private func lookBack() async -> Bool {
        Self.setDate(Date(), "quiet.tried")
        status = "Looking through older ideas…"
        defer { status = nil }
        do {
            let ideas = turn().prefix(2)
            guard let first = ideas.first, let lead = AtlasStore.shared.page(first) else { return false }
            let brought = try await bring(from: lead, second: ideas.dropFirst().first)
            // Turned off, or the account deleted, meanwhile.
            guard enabled else { return false }
            let now = Date()
            Self.setDate(now, "quiet.looked")
            for id in ideas { lookedAt[id] = now }
            if brought != .nothing { extras.append(now) }
            return brought == .piece
        } catch { return false }
    }

    private enum Brought { case nothing, question, piece }

    private func bring(from lead: AtlasPage, second: String?) async throws -> Brought {
        let atlas = AtlasStore.shared, works = WorksStore.shared
        // The idea whose turn it is, the ones nearest to it, where a connection is likely, and one from somewhere else.
        var ids = [lead.id]
        for c in await atlas.shortlist(for: "\(lead.title). \(lead.summary) \(lead.thinking ?? "")", limit: 4) where !ids.contains(c.page.id) && ids.count < 3 { ids.append(c.page.id) }
        if let second, !ids.contains(second) { ids.append(second) }
        let pages = ids.compactMap { atlas.page($0) }
        var used: [Journal] = []
        for p in pages {
            for j in OpenQuiet.spread(entries(on: p.id), p.id == lead.id ? 4 : 2) where !used.contains(where: { $0.id == j.id }) { used.append(j) }
        }
        guard !used.isEmpty else { return .nothing }
        let steps = Set(pages.flatMap { atlas.path(of: $0.id) }.compactMap(\.journalID))
        let older = OpenRenewal.mayRenew(renewals, now: Date()) ? OpenQuiet.improvable(works.blocks, steps: steps, now: Date()) { works.thumb(on: $0) == .down || rewriting.contains($0.id) } : []
        let kinds = OpenKind.allCases.filter { $0 != .clip && mayMake($0) && ($0 != .told || used.allSatisfy { Self.canTell($0.body) }) }
        let mayAsk = question == nil
        guard !kinds.isEmpty || !older.isEmpty || mayAsk else { return .nothing }

        var parts = [OpenQuiet.today] + pages.map(Self.idea)
        parts += used.enumerated().map { n, j in Self.earlier(j, number: n + 1, limit: 3000) }
        parts += alreadyMade(steps: steps)
        if !asked.isEmpty { parts.append("<asked-before>\n" + asked.map { "- " + $0 }.joined(separator: "\n") + "\n</asked-before>") }
        let material = parts.joined(separator: "\n\n")
        let reply = try await OpenModel.ask(rules: OpenQuiet.rules(kinds, improve: !older.isEmpty, ask: mayAsk),
                                            material: older.isEmpty ? material : material + "\n\n" + OpenRenewal.material(older, verdict: { works.verdict(on: $0) }), effort: "high")
        guard OpenSafety.declined(reply) == nil else { return .nothing }
        guard let choice = OpenQuiet.choice(reply, kinds: kinds, entries: used.count, pieces: older.count, ask: mayAsk) else {
            throw OpenModel.Problem(message: "The open model's answer could not be read.")
        }
        switch choice {
        case .nothing: return .nothing
        case .ask(let q):
            guard enabled, question == nil, try await OpenSafety.check([q]).isEmpty, enabled else { return .nothing }
            ask(q)
            return .question
        case .improve(let n, let point, let from):
            let old = older[n]
            guard let kind = OpenKind(workID: old.workID), let d = try await writeQuietly(kind, request: material + OpenQuiet.change(old, point: point), from: used),
                  OpenRenewal.isChange(d.body, of: old.body) else { return .nothing }
            // Changed, turned down or taken away meanwhile.
            guard enabled, let there = works.blocks.first(where: { $0.id == old.id }), !there.deleted, there.revisedAt == old.revisedAt,
                  works.thumb(on: there) != .down, !rewriting.contains(old.id) else { return .nothing }
            var draft = d
            if draft.title.isEmpty { draft.title = old.title }
            let sources = from.map { used[$0].id }
            var new = block(kind, draft, id: old.id, workID: old.workID, journal: sources.first ?? old.journalIDs.first ?? used[0].id)
            if !sources.isEmpty { new.journalIDs = sources }
            new.follow(there)
            // Until the changed words have a picture of their own.
            if let svg = there.svg { new.svg = svg; new.stage = .image }
            works.saveOpen(new, kind: kind)
            renewals.append(Date())
            return .piece
        case .make(let plan, let from):
            let request = material + "\n\n\(plan.wish) It stands on the entries \(from.map { String($0 + 1) }.joined(separator: ", "))."
            guard let d = try await writeQuietly(plan.kind, request: request, from: from.map { used[$0] }) else { return .nothing }
            // An entry it stands on was deleted meanwhile.
            guard enabled, from.allSatisfy({ i in Store.shared.journal(used[i].id).map { !$0.deleted } ?? false }) else { return .nothing }
            let sources = from.map { used[$0].id }
            let idea = pages.first { p in atlas.path(of: p.id).contains { $0.journalID == sources[0] } }?.id ?? lead.id
            let id = Block.openPrefix + UUID().uuidString.lowercased()
            if let pictures = d.plan {
                stories.append(story(plan.kind, d, pictures, id: id, workID: plan.kind.workID(idea: idea), idea: idea, journal: sources[0], text: d.body))
            } else {
                var b = block(plan.kind, d, id: id, workID: plan.kind.workID(idea: idea), journal: sources[0])
                b.journalIDs = sources
                works.saveOpen(b, kind: plan.kind, idea: idea)
            }
            return .piece
        }
    }

    /// Nil also when the model declined or the check blocked it: nobody asked for this piece, so there is no notice.
    private func writeQuietly(_ kind: OpenKind, request: String, from entries: [Journal]) async throws -> OpenPrompt.Draft? {
        do {
            guard let first = try await write(kind, request: request, entry: "") else { return nil }
            let said = entries.map { Self.earlier($0, limit: 3000) }.joined(separator: "\n\n")
            guard let d = try await OpenEditor.read(first, kind, said: said, write: { try await self.write(kind, request: request + $0, entry: "") }), try await OpenSafety.check([d.checked]).isEmpty else { return nil }
            return d
        } catch is OpenSafety.Refused { return nil }
    }

    private func mayMake(_ kind: OpenKind) -> Bool {
        let now = Date(), blocks = WorksStore.shared.blocks
        let made = blocks.filter { $0.isOpen && OpenKind(workID: $0.workID) == kind }.map { (at: $0.createdAt, painted: $0.look != nil) }
        // A change to a story that is in the Feed is no new one.
        let waiting = stories.filter { s in OpenKind(workID: s.workID) == kind && !blocks.contains { $0.id == s.id } }.map { _ in (at: now, painted: true) }
        return kind.hasRoom(after: made + waiting, paints: OpenModel.mayPaint, now: now)
    }

    /// Nil when two answers in a row were not usable: then the piece is left out.
    private func write(_ kind: OpenKind, request: String, entry: String, looks: [PictureLook]? = nil) async throws -> OpenPrompt.Draft? {
        let looks = looks ?? self.looks()
        for _ in 0..<2 {
            let answer = try await OpenModel.ask(rules: OpenPrompt.write(kind, looks: looks), material: request, effort: "high")
            if let reason = OpenSafety.declined(answer) { throw OpenSafety.Refused(reason: reason) }
            if var d = OpenPrompt.draft(answer, kind: kind, entry: entry) {
                // Only a look that was offered counts.
                let wished = d.plan?.look
                d.plan?.look = (looks.first { $0.rawValue == wished } ?? looks.randomElement())?.rawValue
                return d
            }
        }
        return nil
    }

    private func block(_ kind: OpenKind, _ d: OpenPrompt.Draft, id: String, workID: String, journal: String) -> Block {
        let now = Date()
        let svg = kind == .card ? OpenCard.svg(d.body, about: d.title, mood: d.mood, seed: id + d.body).flatMap { SVGCheck.isSafe($0) ? $0 : nil } : nil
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
                    // Any look can be asked for, and otherwise it keeps the one it has.
                    let kept = b.look.map { "\nIts pictures have the look \"\($0)\". Keep that one unless the note is about how they look." } ?? ""
                    guard let d = try await self.write(kind, request: request + kept, entry: j.body, looks: OpenModel.mayPaint ? PictureLook.allCases : []) else {
                        throw OpenModel.Problem(message: "The change did not work out. Try saying it another way.")
                    }
                    if let reason = try await OpenSafety.check([d.checked])[0] { throw OpenSafety.Refused(reason: reason, note: true) }
                    if let plan = d.plan {
                        self.stories.append(self.story(kind, d, plan, id: b.id, workID: b.workID, idea: nil, journal: journal, text: d.body))
                        self.status = nil
                        return
                    }
                    var new = self.block(kind, d, id: b.id, workID: b.workID, journal: journal)
                    new.follow(b)
                    new.adds = b.adds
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

    /// There is a voice for its language. With Private AI, or without a yes to it, there is none.
    private static func canTell(_ text: String) -> Bool { OpenModel.mayPaint && OpenModel.voice(for: text) != nil }

    private static func hasRecording(_ j: Journal) -> Bool {
        j.audioPaths.contains {
            AudioRecorder.absoluteURL(forMediaRelativePath: $0).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    private static func entry(_ j: Journal) -> String {
        "<entry date=\"\(j.createdAt.formatted(.iso8601.year().month().day()))\">\n\(j.title)\n\n\(j.body.prefix(24_000))\n</entry>"
            + (j.about.map { "\n\n" + $0.forModel } ?? "")
    }

    /// For a recording that was made long ago and added now.
    private static func age(_ j: Journal) -> String {
        guard j.isOld() else { return "" }
        let today = Date().formatted(.iso8601.year().month().day())
        return "\n\n<note>This entry is an older recording that the person added today, \(today). Go by its date: steps and entries with a later date say what they think now. "
            + "Never let it take back something newer. It can show where a thought began, or bring in one that is missing.</note>"
    }

    /// The ideas an entry touches.
    private func pages(for j: Journal) async -> [AtlasPage] {
        let atlas = AtlasStore.shared
        var ids = atlas.snippet(forJournal: j.id)?.pageIDs ?? []
        // The open model has already said which ideas the entry moves; otherwise the nearest ones come along.
        if !mapsIdeas || ids.isEmpty { for c in await atlas.shortlist(for: j.body, limit: 3) where !ids.contains(c.page.id) { ids.append(c.page.id) } }
        return ids.prefix(4).compactMap { atlas.page($0) }
    }

    /// The entry, the ideas it touches with where the thinking stands, a few earlier entries on them, and what the
    /// was already made.
    /// `going`: for the question what to make, the ideas as they stood before, and the collections, take the place of the ideas as they are now.
    private func material(for j: Journal, going: OpenGoing? = nil) async -> String {
        let atlas = AtlasStore.shared, store = Store.shared
        let pages = await pages(for: j)
        var parts = [Self.entry(j) + Self.age(j)]
        if let going { parts.append(going.text) } else { parts += pages.map(Self.idea) }
        var earlier: [Journal] = []
        for p in pages {
            for s in atlas.path(of: p.id) {
                guard earlier.count < 5, let id = s.journalID, id != j.id, !earlier.contains(where: { $0.id == id }),
                      let e = store.journal(id), !e.deleted, e.createdAt < j.createdAt || j.isOld() else { continue }
                earlier.append(e)
            }
        }
        for e in earlier { parts.append(Self.earlier(e, limit: 4000)) }
        parts += alreadyMade()
        return parts.joined(separator: "\n\n")
    }

    private static func idea(_ p: AtlasPage) -> String {
        "<idea title=\"\(p.title)\">\n\(p.summary)\n\(p.thinking.map { "Where the thinking stands: " + $0 } ?? "")\n</idea>"
    }

    private static func earlier(_ e: Journal, number: Int? = nil, limit: Int) -> String {
        "<earlier-entry \(number.map { "n=\"\($0)\" " } ?? "")date=\"\(e.createdAt.formatted(.iso8601.year().month().day()))\">\n\(e.title)\n\n\(e.body.prefix(limit))\n</earlier-entry>"
    }

    /// `steps`: also everything that was made from these entries, however old.
    private func alreadyMade(steps: Set<String> = []) -> [String] {
        let works = WorksStore.shared
        let made = works.blocks.filter { !$0.deleted && !$0.isIdea }.sorted { $0.createdAt > $1.createdAt }
        // The newest, and older ones that were liked or disliked.
        let rest = made.dropFirst(12), near = rest.filter { !steps.isDisjoint(with: $0.journalIDs) }.prefix(30)
        let told = made.prefix(12) + near + rest.filter { b in works.thumb(on: b) != nil && !near.contains { $0.id == b.id } }.prefix(12)
        let waiting = stories.map { "- \($0.title): \($0.words.joined(separator: " ").prefix(200))" }
        let list = waiting + told.map { "- \($0.title)\(works.verdict(on: $0)): \($0.body.prefix(200))" }
        return list.isEmpty ? [] : ["<already-made>\n" + list.joined(separator: "\n") + "\n</already-made>"]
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
        // It still draws on what it was first made from.
        journalIDs = old.journalIDs + journalIDs.filter { !old.journalIDs.contains($0) }
    }
}

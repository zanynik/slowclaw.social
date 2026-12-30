import Foundation

// Discover: things from the outside world, chosen for the ideas in your atlas.
// The works agent (docs/discovery-agent.md) writes the finds; this app only reads them.
// The owner's reactions (keep, not for me, a note, opened) are written here and read by the agent.
// Keep in step with supabase/migrations/20261223160000_discover_finds.sql, 20261226180000_discover_cards.sql and web/app.js.

/// What a find is for. Every find has exactly one job.
enum FindRole: String, Codable, CaseIterable, Identifiable {
    case gap, extend, challenge
    var id: String { rawValue }
    var label: String {
        switch self {
        case .gap: return "Fill a gap"
        case .extend: return "Go further"
        case .challenge: return "Think again"
        }
    }
    var symbol: String {
        switch self {
        case .gap: return "puzzlepiece"
        case .extend: return "arrow.up.right"
        case .challenge: return "arrow.triangle.2.circlepath"
        }
    }
}

enum FindFormat: String, Codable {
    case article, essay, news, paper, video, podcast, book
    var label: String { rawValue.capitalized }
    /// The word on the button that opens it.
    var verb: String {
        switch self {
        case .video: return "Watch"
        case .podcast: return "Listen"
        case .book: return "See the book"
        default: return "Read"
        }
    }
    var lengthWord: String {
        switch self {
        case .video, .podcast: return "min"
        default: return "min read"
        }
    }
}

struct Find: Codable, Identifiable, Hashable {
    var id: String
    var role: FindRole
    var pageIDs: [String]
    var title: String
    var url: String
    var source: String
    var author: String
    var format: FindFormat
    var minutes: Int?
    /// "2026-12-23", as the database keeps it.
    var publishedOn: String?
    var gist: String
    var why: String
    var question: String
    /// Place in Discover, 1 at the top; the agent ranks again on every run.
    var rank: Int? = nil
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    /// Set when the find is a piece another person published in the commons.
    var commonsID: String? = nil
    /// One line that makes someone want to know more. The title stays as published.
    var hook: String? = nil
    /// The card's picture, and for a long read the slides after it with its main points, drawn by the agent.
    var svg: String? = nil
    var slides: [String]? = nil
    /// Where in the video the part that matters begins, in seconds.
    var startsAt: Int? = nil
    /// From outside the usual subjects, once a day.
    var surprise: Bool? = nil

    var isSurprise: Bool { surprise == true }
    /// Chosen on this phone by the open model (`OpenDiscover`). It is never synced.
    var isOpen: Bool { id.hasPrefix(Block.openPrefix) }
    var headline: String { hook.flatMap { $0.isEmpty ? nil : $0 } ?? title }
    var youTubeID: String? { YouTube.id(url) }
    /// The drawing, in the shape that the Feed's views draw, turn and share.
    var drawing: Block {
        Block(id: id, workID: "", parentID: nil, position: 0, title: headline, stage: .image, body: gist, revisedAt: updatedAt, history: [],
              image: nil, caption: "", action: .share, actionTo: "", doneAt: nil, doneURL: nil, journalIDs: [], createdAt: createdAt,
              updatedAt: updatedAt, deleted: false, svg: svg, slides: slides)
    }

    var link: URL? { url.lowercased().hasPrefix("https://") ? URL(string: url) : nil }

    /// "Example Review · user_a · Essay · 12 min read · Nov 2016"
    var details: String {
        var parts = [source, author == source ? "" : author, format.label]
        if let minutes { parts.append("\(minutes) \(format.lengthWord)") }
        if let day = publishedOn, let date = CloudDates.parse(day + "T12:00:00Z") {
            parts.append(date.formatted(.dateTime.month(.abbreviated).year()))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum YouTube {
    /// The video's id, from the addresses YouTube uses; nil for anything else.
    nonisolated static func id(_ address: String) -> String? {
        guard let c = URLComponents(string: address), c.scheme?.lowercased() == "https", let host = c.host?.lowercased() else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        var found: String?
        if host == "youtu.be" { found = parts.first }
        else if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) {
            if c.path == "/watch" { found = c.queryItems?.first { $0.name == "v" }?.value }
            else if parts.count == 2, ["shorts", "embed", "live"].contains(parts[0]) { found = parts[1] }
        }
        guard let found, found.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return found
    }

    /// "12:05", "1:02:05"
    nonisolated static func clock(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// On an account that syncs, Discover has two makers, like the Feed: the works agent (Claude) and the open model on the phone.
/// The owner is moving to the open model in steps, to see what everybody else gets (docs/discovery-agent.md, "Two makers").
/// The agent goes on making cards, because everybody's open model chooses from them. What is held back here can come from it, too.
enum DiscoverMix {
    /// From which day on, and how many of a day's finds by the agent are shown.
    static let steps: [(day: DateComponents, shown: Int)] = [
        (DateComponents(year: 2026, month: 12, day: 28), 4),
        (DateComponents(year: 2027, month: 1, day: 1), 2),
        (DateComponents(year: 2027, month: 1, day: 5), 0),
    ]

    /// Nil: all of them.
    static func shown(on day: Date, calendar: Calendar = .current) -> Int? {
        steps.last { calendar.date(from: $0.day).map { $0 <= day } ?? false }?.shown
    }

    /// The agent's finds that stay out of sight: all but the first few of each day. What was looked at before stays.
    static func heldBack(_ finds: [Find], touched: Set<String>, calendar: Calendar = .current) -> Set<String> {
        let days = Dictionary(grouping: finds.filter { !$0.isOpen }) { calendar.startOfDay(for: $0.createdAt) }
        var out: Set<String> = []
        for (day, list) in days {
            guard let shown = shown(on: day, calendar: calendar) else { continue }
            out.formUnion(list.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }.dropFirst(shown).map(\.id))
        }
        return out.subtracting(touched)
    }

    /// One of each in turn, so that neither maker's cards bury the other's.
    static func inTurn(_ a: [Find], _ b: [Find]) -> [Find] {
        (0..<max(a.count, b.count)).flatMap { i in [a, b].compactMap { i < $0.count ? $0[i] : nil } }
    }
}

enum FindReactionKind: String, Codable {
    case up, down, note, opened
}

struct FindReaction: Codable, Identifiable, Hashable {
    var id: String
    var findID: String
    var kind: FindReactionKind
    var note: String
    var seconds: Int
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    var dirty: Bool
}

/// One look by the agent, with every search it sent to the web.
struct DiscoverRun: Codable, Identifiable, Hashable {
    var id: String
    var startedAt: Date
    var summary: String
    var searches: [String]

    var isOpen: Bool { id.hasPrefix(Block.openPrefix) }
}

/// An article read in the News tab of earlier versions; still listed under History.
struct ReadRecord: Codable, Identifiable, Hashable {
    var id: String { url }
    var url: String
    var title: String
    var source: String
    var openedAt: Date
    var seconds: Int
}

@MainActor
final class DiscoverStore: ObservableObject {
    static let shared = DiscoverStore()

    @Published private(set) var finds: [Find] = []
    @Published private(set) var reactions: [FindReaction] = []
    @Published private(set) var runs: [DiscoverRun] = []
    /// What was read in earlier versions of Discover (read once from their file, never changed).
    let earlierReading: [ReadRecord]
    var onLocalChange: (@MainActor () -> Void)?
    /// The find that a thumbs-down has just hidden, while Undo is offered.
    @Published var justPutAway: Find?
    /// Said once after a report or a block. The card itself is gone by then.
    @Published var confirmed: String?
    /// Finds that were on the screen, on this phone. What is not in here is new.
    private(set) var seen = Set(UserDefaults.standard.stringArray(forKey: DiscoverStore.seenKey) ?? [])
    private static let seenKey = "slowclaw.discover.seen"
    private var saveTask: Task<Void, Never>?

    private struct Snapshot: Codable {
        var finds: [Find]
        var reactions: [FindReaction]
        var runs: [DiscoverRun]
    }

    private static func file(_ name: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SlowClaw", isDirectory: true).appendingPathComponent(name)
    }

    init() {
        let news = try? Data(contentsOf: DiscoverStore.file("news.json"))
        earlierReading = news.map { DiscoverStore.earlierReading(from: $0) } ?? []
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: Self.file("discover.json")), let s = try? d.decode(Snapshot.self, from: data) {
            finds = s.finds; reactions = s.reactions; runs = s.runs
        }
    }

    nonisolated static func earlierReading(from data: Data) -> [ReadRecord] {
        struct Old: Decodable { var history: [ReadRecord]? }
        return (try? JSONDecoder().decode(Old.self, from: data))?.history ?? []
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        guard let data = try? e.encode(Snapshot(finds: finds, reactions: reactions, runs: runs)) else { return }
        let url = Self.file("discover.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Queries

    func reactions(for findID: String) -> [FindReaction] {
        reactions.filter { $0.findID == findID && !$0.deleted }.sorted { $0.createdAt < $1.createdAt }
    }

    func has(_ kind: FindReactionKind, _ findID: String) -> Bool {
        reactions.contains { $0.findID == findID && $0.kind == kind && !$0.deleted }
    }

    /// The agent's order, most important first; what it has not ranked follows, newest first.
    nonisolated static func inOrder(_ a: Find, _ b: Find) -> Bool {
        let x = a.rank ?? Int.max, y = b.rank ?? Int.max
        return x == y ? a.createdAt > b.createdAt : x < y
    }

    /// Both makers fill Discover: this account syncs, and the open model is on.
    var hasTwoMakers: Bool { CloudSync.shared.syncs && OpenWriter.shared.enabled }
    var heldBack: Set<String> {
        hasTwoMakers ? DiscoverMix.heldBack(finds, touched: seen.union(reactions.map(\.findID))) : []
    }

    /// Everything not turned down, most important first.
    var visible: [Find] {
        let held = heldBack
        let list = finds.filter { !$0.deleted && $0.link != nil && !held.contains($0.id) && !has(.down, $0.id) }.sorted(by: DiscoverStore.inOrder)
        return hasTwoMakers ? DiscoverMix.inTurn(list.filter(\.isOpen), list.filter { !$0.isOpen }) : list
    }

    var kept: [Find] { visible.filter { has(.up, $0.id) } }
    /// What was turned down, the latest first, with the reason if one was given.
    var disliked: [(find: Find, why: String)] {
        reactions.filter { $0.kind == .down && !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { r in finds.first { $0.id == r.findID && !$0.deleted && $0.link != nil }.map { ($0, r.note) } }
    }
    /// For the tab's badge, as on the Feed.
    var newCount: Int { let old = seenOrOpened; return visible.filter { !old.contains($0.id) }.count }
    /// The last look of each maker, so that every search stays in sight.
    var lastRuns: [DiscoverRun] {
        let newest = runs.sorted { $0.startedAt > $1.startedAt }
        return [newest.first(where: \.isOpen), newest.first { !$0.isOpen }].compactMap { $0 }.sorted { $0.startedAt > $1.startedAt }
    }

    /// Finds that were opened, with when and for how long; most recent first.
    struct Opened: Identifiable {
        var find: Find
        var at: Date
        var seconds: Int
        var id: String { find.id }
    }
    var opened: [Opened] {
        reactions.filter { $0.kind == .opened && !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { r in
                guard let f = finds.first(where: { $0.id == r.findID && !$0.deleted }) else { return nil }
                return Opened(find: f, at: r.updatedAt, seconds: r.seconds)
            }
    }

    /// What to go through now, and what was seen or opened before. `before` is held still while someone looks, so that no
    /// card moves away under the thumb.
    nonisolated static func split(_ list: [Find], before: Set<String>) -> (new: [Find], earlier: [Find]) {
        (list.filter { !before.contains($0.id) }, list.filter { before.contains($0.id) })
    }

    var seenOrOpened: Set<String> { seen.union(reactions.filter { $0.kind == .opened && !$0.deleted }.map(\.findID)) }

    func markSeen(_ id: String) {
        guard seen.insert(id).inserted else { return }
        // Finds that are gone need no memory.
        let there = Set(finds.map(\.id))
        if there.contains(id) { seen.formIntersection(there) }
        UserDefaults.standard.set(Array(seen), forKey: Self.seenKey)
    }

    // MARK: - Owner actions

    /// A double tap likes, and never takes a like back.
    func like(_ f: Find) { if !has(.up, f.id) { toggle(.up, f) } }

    /// A spoken reply counts as having looked at it.
    func answered(_ findID: String) {
        if let f = finds.first(where: { $0.id == findID }) { markOpened(f) }
    }

    /// Like or dislike; tapping the same one again takes it back.
    func toggle(_ kind: FindReactionKind, _ f: Find) {
        let had = has(kind, f.id)
        let now = Date()
        for i in reactions.indices where reactions[i].findID == f.id && !reactions[i].deleted
            && (reactions[i].kind == .up || reactions[i].kind == .down) {
            reactions[i].deleted = true; reactions[i].updatedAt = now; reactions[i].dirty = true
        }
        if !had { add(kind, f) }
        justPutAway = kind == .down && !had ? f : nil
        changed()
    }

    /// Why a find was turned down, kept with the dislike.
    func sayWhy(_ reason: String, _ f: Find) {
        guard let i = reactions.lastIndex(where: { $0.findID == f.id && $0.kind == .down && !$0.deleted }) else { return }
        reactions[i].note = reason
        reactions[i].updatedAt = max(Date(), reactions[i].updatedAt.addingTimeInterval(0.001))
        reactions[i].dirty = true
        changed()
    }

    func addNote(_ text: String, _ f: Find) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        guard !clean.isEmpty else { return }
        add(.note, f, note: clean)
        changed()
    }

    /// Marks a find as opened; opening it again adds to its time.
    func markOpened(_ f: Find, seconds: Int = 0) {
        if let i = reactions.firstIndex(where: { $0.findID == f.id && $0.kind == .opened && !$0.deleted }) {
            reactions[i].seconds = min(1_000_000, reactions[i].seconds + max(0, seconds))
            reactions[i].updatedAt = Date(); reactions[i].dirty = true
        } else {
            add(.opened, f, seconds: max(0, seconds))
        }
        changed()
    }

    /// Reports a piece from the commons and hides it here.
    func report(_ f: Find, _ reason: ReportReason) async throws {
        guard let piece = f.commonsID else { return }
        try await CloudSync.shared.call("commons_report", ["p_piece": piece, "p_reason": reason.rawValue])
        if !has(.down, f.id) { toggle(.down, f) }
        justPutAway = nil
        confirmed = "Thank you for the report. We look at it within 24 hours. The piece is hidden for you."
    }

    /// Nothing more from the author of this piece. The server removes their other finds too.
    func blockAuthor(_ f: Find) async throws {
        guard let piece = f.commonsID else { return }
        try await CloudSync.shared.call("commons_mute", ["p_piece": piece])
        if let i = finds.firstIndex(where: { $0.id == f.id }) { finds[i].deleted = true }
        if CloudSync.shared.phoneOnly || hasTwoMakers {
            // The open model's finds are only here, so their other pieces are taken out here.
            OpenDiscover.shared.mute(piece: piece)
            for i in finds.indices where finds[i].commonsID != nil && finds[i].author == f.author { finds[i].deleted = true }
        }
        scheduleSave()
        confirmed = "\(f.author.isEmpty ? "The author" : f.author) is blocked. You will not see their pieces in Discover again."
        await CloudSync.shared.sync()
    }

    private func add(_ kind: FindReactionKind, _ f: Find, note: String = "", seconds: Int = 0) {
        let now = Date()
        reactions.append(FindReaction(id: newID("react"), findID: f.id, kind: kind, note: note, seconds: seconds,
                                      createdAt: now, updatedAt: now, deleted: false, dirty: true))
    }

    private func changed() {
        scheduleSave()
        onLocalChange?()
    }

    /// What this phone found by itself (`OpenDiscover`).
    func addOpen(_ found: [Find], run: DiscoverRun) {
        finds.append(contentsOf: found)
        runs = Array(([run] + runs).prefix(5))
        scheduleSave()
    }

    /// The open model's drawing for one of these.
    func setPicture(_ svg: String, on id: String) {
        guard let i = finds.firstIndex(where: { $0.id == id && !$0.deleted }), SVGCheck.isSafe(svg) else { return }
        finds[i].svg = svg
        finds[i].updatedAt = Date()
        scheduleSave()
    }

    // MARK: - Sync

    /// What the open model found is not on the server, so neither is what was said about it.
    var dirtyReactions: [FindReaction] { reactions.filter { $0.dirty && !$0.findID.hasPrefix(Block.openPrefix) } }

    func markPushed(_ pushed: [FindReaction]) {
        for x in pushed {
            if let i = reactions.firstIndex(where: { $0.id == x.id }), reactions[i].updatedAt == x.updatedAt { reactions[i].dirty = false }
        }
        scheduleSave()
    }

    func markAllDirty() {
        for i in reactions.indices { reactions[i].dirty = true }
        scheduleSave()
    }

    func applyRemote(find r: Find) {
        if let i = finds.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt >= finds[i].updatedAt else { return }
            finds[i] = r
        } else { finds.append(r) }
        scheduleSave()
    }

    func applyRemote(reaction r: FindReaction) {
        if let i = reactions.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt > reactions[i].updatedAt else { return }
            reactions[i] = r
        } else { reactions.append(r) }
        scheduleSave()
    }

    func applyRemote(runs rows: [DiscoverRun]) {
        guard !rows.isEmpty else { return }
        runs = rows + runs.filter(\.isOpen).prefix(5)
        scheduleSave()
    }

    // MARK: - Row mapping

    nonisolated static func find(from r: [String: Any]) -> Find? {
        guard let id = r["id"] as? String, let role = FindRole(rawValue: r["role"] as? String ?? ""),
              let title = r["title"] as? String, let url = r["url"] as? String,
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        let svg = (r["svg"] as? String).flatMap { SVGCheck.isSafe($0) ? $0 : nil }
        return Find(id: id, role: role, pageIDs: r["page_ids"] as? [String] ?? [], title: title, url: url,
                    source: r["source"] as? String ?? "", author: r["author"] as? String ?? "",
                    format: FindFormat(rawValue: r["format"] as? String ?? "") ?? .article,
                    minutes: (r["minutes"] as? NSNumber)?.intValue, publishedOn: r["published_on"] as? String,
                    gist: r["gist"] as? String ?? "", why: r["why"] as? String ?? "", question: r["question"] as? String ?? "",
                    rank: (r["rank"] as? NSNumber)?.intValue,
                    createdAt: created, updatedAt: updated, deleted: r["deleted"] as? Bool ?? false,
                    commonsID: r["commons_id"] as? String, hook: r["hook"] as? String, svg: svg,
                    slides: (r["slides"] as? [String]).flatMap { svg != nil && (1...9).contains($0.count) && $0.allSatisfy(SVGCheck.isSafe) ? $0 : nil },
                    startsAt: (r["starts_at"] as? NSNumber)?.intValue, surprise: r["surprise"] as? Bool)
    }

    nonisolated static func reaction(from r: [String: Any]) -> FindReaction? {
        guard let id = r["id"] as? String, let findID = r["find_id"] as? String,
              let kind = FindReactionKind(rawValue: r["kind"] as? String ?? ""),
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        return FindReaction(id: id, findID: findID, kind: kind, note: r["note"] as? String ?? "",
                            seconds: (r["seconds"] as? NSNumber)?.intValue ?? 0, createdAt: created, updatedAt: updated,
                            deleted: r["deleted"] as? Bool ?? false, dirty: false)
    }

    nonisolated static func run(from r: [String: Any]) -> DiscoverRun? {
        guard let id = r["id"] as? String, let started = CloudDates.parse(r["started_at"] as? String) else { return nil }
        return DiscoverRun(id: id, startedAt: started, summary: r["summary"] as? String ?? "",
                           searches: r["searches"] as? [String] ?? [])
    }

    nonisolated static func row(from x: FindReaction, user: String?) -> [String: Any] {
        var r: [String: Any] = ["id": x.id, "find_id": x.findID, "kind": x.kind.rawValue, "note": x.note, "seconds": x.seconds,
                                "created_at": CloudDates.format(x.createdAt), "updated_at": CloudDates.format(x.updatedAt),
                                "deleted": x.deleted]
        if let user { r["user_id"] = user }
        return r
    }

    /// For the local view: finds as the website reads them.
    nonisolated static func row(from f: Find) -> [String: Any] {
        var r: [String: Any] = ["id": f.id, "role": f.role.rawValue, "page_ids": f.pageIDs, "title": f.title, "url": f.url]
        r["source"] = f.source
        r["author"] = f.author
        r["format"] = f.format.rawValue
        r["minutes"] = f.minutes.map { $0 as Any } ?? NSNull()
        r["published_on"] = f.publishedOn.map { $0 as Any } ?? NSNull()
        r["gist"] = f.gist
        r["why"] = f.why
        r["question"] = f.question
        r["rank"] = f.rank.map { $0 as Any } ?? NSNull()
        r["created_at"] = CloudDates.format(f.createdAt)
        r["updated_at"] = CloudDates.format(f.updatedAt)
        r["deleted"] = f.deleted
        r["commons_id"] = f.commonsID.map { $0 as Any } ?? NSNull()
        r["hook"] = f.hook ?? ""
        r["svg"] = f.svg.map { $0 as Any } ?? NSNull()
        r["slides"] = f.slides.map { $0 as Any } ?? NSNull()
        r["starts_at"] = f.startsAt.map { $0 as Any } ?? NSNull()
        r["surprise"] = f.isSurprise
        return r
    }

    nonisolated static func row(from r: DiscoverRun) -> [String: Any] {
        ["id": r.id, "started_at": CloudDates.format(r.startedAt), "summary": r.summary, "searches": r.searches]
    }
}

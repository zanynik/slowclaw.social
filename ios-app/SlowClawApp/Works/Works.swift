import Foundation
import UIKit

// Works: the finished things that journaling produces, shown in the Feed.
// The works agent (docs/works-agent.md) writes works and blocks; this app only reads them.
// The owner's reactions (up, down, a note, approval to publish) are written here and read by the agent.
// Keep in step with supabase/migrations/20261220120000_works.sql and web/app.js.

enum BlockStage: String, Codable, CaseIterable {
    case text, image, threeD = "3d", video
    var label: String {
        switch self {
        case .text: return "Text"
        case .image: return "Picture"
        case .threeD: return "3D"
        case .video: return "Video"
        }
    }
}

enum BlockAction: String, Codable {
    case none, share, send, publish
}

enum ReactionKind: String, Codable {
    case up, down, note, approve
    /// "Make clip" on a proposal.
    case film
}

struct Work: Codable, Identifiable, Hashable {
    var id: String
    var pageID: String?
    var title: String
    var kind: String
    var summary: String
    var publishedURL: String?
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    /// A cover drawing (SVG) made by the agent; the work's thumbnail in Projects.
    var cover: String? = nil
}

/// One run of the scheduled works agent, written by the agent; the app only reads it.
struct AgentRun: Codable, Identifiable, Hashable {
    var id: String
    var startedAt: Date
    var finishedAt: Date?
}

struct BlockVersion: Codable, Hashable {
    var at: Date
    var body: String
}

struct Block: Codable, Identifiable, Hashable {
    var id: String
    var workID: String
    var parentID: String?
    var position: Double
    var title: String
    var stage: BlockStage
    var body: String
    var revisedAt: Date
    var history: [BlockVersion]
    var image: String?
    var caption: String
    var action: BlockAction
    var actionTo: String
    var doneAt: Date?
    var doneURL: String?
    var journalIDs: [String]
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    /// A picture drawn by the agent, as SVG text; only shapes and text, checked by `SVGCheck`.
    var svg: String? = nil
    /// A short film of the block: its path in the private bucket, checked by `ClipStore.isSafe`.
    var video: String? = nil
    /// A passage of a recording to hear as a clip, made on this phone (`VoiceClipStore`).
    var clip: ClipSpec? = nil
    /// The block's piece in the commons, once it is published there.
    var commonsID: String? = nil
    /// When the piece last deserved the top of the Feed: made, really rewritten, filmed, or changed after a comment.
    /// Kept by the database (20261226060000_feed_cards.sql); pieces of the open model have none and change only by a rewrite.
    var surfacedAt: Date? = nil

    /// Every version of the body, oldest first, ending with the current one.
    var versions: [BlockVersion] { history + [BlockVersion(at: revisedAt, body: body)] }
    /// The Feed's order. A new picture or a typo does not bring a piece back.
    var shownAt: Date { surfacedAt ?? max(createdAt, revisedAt) }
    /// Back in the Feed with a new text, and not only with the film it was waiting for.
    var isRenewed: Bool { shownAt.timeIntervalSince(createdAt) > 60 && (video == nil || clip != nil) }
    /// When anything about the block last changed, for the order in Projects.
    var changedAt: Date { max(revisedAt, updatedAt) }
    var safeDoneURL: URL? {
        guard let s = doneURL, s.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
    var commonsURL: URL? { Commons.page(commonsID) }
    /// Out in the world: in the commons, on the owner's website, or both.
    var isPublished: Bool { doneAt != nil || commonsURL != nil }
    /// An idea for a short clip that the agent makes only when asked (docs/works-agent.md, Videos).
    var isProposal: Bool { stage == .video && video == nil && clip == nil }

    /// What it is, for the top line of its card.
    func label(workKind: String?) -> String {
        if isProposal { return "Clip idea" }
        if clip != nil { return "Voice clip" }
        if video != nil { return "Short film" }
        switch workKind {
        case "script": return "Scene"
        case "book": return "Chapter"
        case "essay": return "Essay"
        case "email": return "Letter"
        case "post": return "Short post"
        case "card": return "Quote card"
        case "game": return "Game"
        default: return isOpen ? "Piece" : "Document"
        }
    }

    /// Where the block is on its way out. A tap on Publish counts for the text it was made on: when the
    /// agent improves the block after that, the public copy stays as it was until the next tap.
    func publishState(approvedAt: Date?) -> PublishState {
        let current = approvedAt.map { $0 >= revisedAt } ?? false
        guard isPublished else { return current ? .queued : .draft }
        guard let approvedAt else { return .out }
        if !current { return .improved }
        if let doneAt, approvedAt > doneAt { return .updating }
        return .out
    }
}

enum PublishState { case draft, queued, out, improved, updating }

/// Which pieces Projects shows.
enum PieceFilter: String, CaseIterable, Identifiable {
    case all, drafts, published
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "All"
        case .drafts: return "Drafts"
        case .published: return "Published"
        }
    }

    func shows(_ b: Block) -> Bool {
        switch self {
        case .all: return true
        case .drafts: return !b.isPublished
        case .published: return b.isPublished
        }
    }

    /// "3 parts", "1 draft", "2 published".
    func count(_ n: Int) -> String {
        switch self {
        case .all: return "\(n) \(n == 1 ? "part" : "parts")"
        case .drafts: return "\(n) \(n == 1 ? "draft" : "drafts")"
        case .published: return "\(n) published"
        }
    }
}

/// The commons: published pieces, open to everyone at slowclaw.social/commons/. Written by the works
/// agent; see supabase/migrations/20261225030000_commons.sql.
enum Commons {
    nonisolated static func page(_ id: String?) -> URL? {
        guard let id, id.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://slowclaw.social/commons/\(id)/")
    }

    /// An author's page, with everything they have published.
    nonisolated static func authorPage(_ id: String?) -> URL? {
        guard let id, id.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil else { return nil }
        return URL(string: "https://slowclaw.social/commons/by/\(id)/")
    }
}

/// Why a piece should not be in the commons.
enum ReportReason: String, CaseIterable, Identifiable {
    case harmful, `private`, copied, spam, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .harmful: return "Harmful or hateful"
        case .private: return "Shares something private"
        case .copied: return "Copies someone's work"
        case .spam: return "Spam"
        case .other: return "Something else"
        }
    }
}

struct BlockReaction: Codable, Identifiable, Hashable {
    var id: String
    var blockID: String
    var workID: String
    var kind: ReactionKind
    var note: String
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    var dirty: Bool
}

@MainActor
final class WorksStore: ObservableObject {
    static let shared = WorksStore()

    @Published private(set) var works: [Work] = []
    @Published private(set) var blocks: [Block] = []
    @Published private(set) var reactions: [BlockReaction] = []
    @Published private(set) var runs: [AgentRun] = []
    /// When the owner last opened the feed, for the tab's badge.
    @Published private(set) var lastLooked: Date?
    /// The owner's address in the commons, once something of theirs is there. Asked for on every sync.
    @Published var authorID: String? = UserDefaults.standard.string(forKey: "slowclaw.commons.author") {
        didSet { UserDefaults.standard.set(authorID, forKey: "slowclaw.commons.author") }
    }
    var onLocalChange: (@MainActor () -> Void)?
    /// The piece that a thumbs-down has just taken out of the Feed, while Undo is offered.
    @Published var justPutAway: Block?
    private var saveTask: Task<Void, Never>?
    private var imageCache: [String: UIImage] = [:]
    @Published private var drawn: [String: UIImage] = [:]
    private var drawing: Set<String> = []

    private struct Snapshot: Codable {
        var works: [Work]
        var blocks: [Block]
        var reactions: [BlockReaction]
        var lastLooked: Date?
        var runs: [AgentRun]?
    }

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SlowClaw", isDirectory: true).appendingPathComponent("works.json")
    }

    init() {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: Self.fileURL), let s = try? d.decode(Snapshot.self, from: data) {
            works = s.works; blocks = s.blocks; reactions = s.reactions; lastLooked = s.lastLooked; runs = s.runs ?? []
        }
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
        let snap = Snapshot(works: works, blocks: blocks, reactions: reactions, lastLooked: lastLooked, runs: runs)
        guard let data = try? e.encode(snap) else { return }
        try? FileManager.default.createDirectory(at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: - Queries

    /// The works agent's works. Those of the open model are only in the Feed, unless it is the only one at work.
    var visibleWorks: [Work] { works.filter { !$0.deleted && (CloudSync.shared.phoneOnly || !$0.id.hasPrefix(Block.openPrefix)) }.sorted { $0.updatedAt > $1.updatedAt } }

    func work(_ id: String?) -> Work? {
        guard let id else { return nil }
        return works.first { $0.id == id && !$0.deleted }
    }

    /// The feed: every block, the newest first. A thumbs-down takes a piece out.
    var feed: [Block] { cards.filter { thumb(on: $0) != .down } }
    /// What a thumbs-down took out of the Feed, for Projects.
    var disliked: [Block] { cards.filter { thumb(on: $0) == .down } }
    private var cards: [Block] {
        let there = Set(works.filter { !$0.deleted }.map(\.id))
        return blocks.filter { !$0.deleted && there.contains($0.workID) }.sorted { $0.shownAt > $1.shownAt }
    }

    /// The pieces of a work, in order. Proposals are only in the Feed.
    func blocks(in workID: String, _ filter: PieceFilter = .all) -> [Block] {
        blocks.filter { $0.workID == workID && !$0.deleted && !$0.isProposal && filter.shows($0) }.sorted { $0.position == $1.position ? $0.createdAt < $1.createdAt : $0.position < $1.position }
    }

    func reactions(for blockID: String) -> [BlockReaction] {
        reactions.filter { $0.blockID == blockID && !$0.deleted }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The owner's current thumb on a block, if any.
    func thumb(for blockID: String) -> ReactionKind? { blocks.first { $0.id == blockID }.flatMap(thumb(on:)) }

    /// A thumbs-down is about the version it was given to: a new one that the owner asked for starts without it.
    func thumb(on b: Block) -> ReactionKind? {
        guard let r = reactions(for: b.id).last(where: { $0.kind == .up || $0.kind == .down }) else { return nil }
        return r.kind == .down && r.updatedAt < b.shownAt ? nil : r.kind
    }

    func filmAsked(_ blockID: String) -> Bool { reactions(for: blockID).contains { $0.kind == .film } }

    func publishState(_ b: Block) -> PublishState {
        // The open model's pieces go out right after the tap, so there is no approval waiting.
        if b.isOpen { return !b.isPublished ? .draft : b.doneAt.map { b.revisedAt > $0 } == true ? .improved : .out }
        return b.publishState(approvedAt: reactions(for: b.id).filter { $0.kind == .approve }.map(\.updatedAt).max())
    }

    var newSinceLastLook: Int {
        guard let lastLooked else { return feed.count }
        return feed.filter { $0.shownAt > lastLooked }.count
    }

    /// The block's picture: a stored image, or the agent's SVG once it has been drawn.
    func image(for b: Block) -> UIImage? {
        let key = b.id + "@" + CloudDates.format(b.updatedAt)
        if b.svg != nil { return drawn[key] }
        guard let s = b.image else { return nil }
        if let cached = imageCache[key] { return cached }
        guard let comma = s.firstIndex(of: ","), let data = Data(base64Encoded: String(s[s.index(after: comma)...])),
              let img = UIImage(data: data) else { return nil }
        imageCache[key] = img
        return img
    }

    /// A quote card: its words are in the picture, so they are not repeated under it.
    func isCard(_ b: Block) -> Bool { work(b.workID)?.kind == "card" && hasPicture(b) }

    func hasPicture(_ b: Block) -> Bool { b.svg != nil || b.image != nil }

    /// The work's thumbnail: its cover once drawn, else the first picture among its blocks.
    func thumbnail(for w: Work) -> UIImage? {
        if w.cover != nil, let img = drawn["cover:" + w.id + "@" + CloudDates.format(w.updatedAt)] { return img }
        return blocks(in: w.id).lazy.compactMap { self.image(for: $0) }.first
    }

    /// Draws the cover, or else the first block picture, for a work's thumbnail.
    func drawThumbnail(_ w: Work) async {
        if let svg = w.cover {
            let key = "cover:" + w.id + "@" + CloudDates.format(w.updatedAt)
            guard drawn[key] == nil, !drawing.contains(key) else { return }
            drawing.insert(key)
            defer { drawing.remove(key) }
            if let img = await SVGRaster.render(svg) { drawn[key] = img }
        } else if let b = blocks(in: w.id).first(where: { $0.svg != nil }) {
            await drawPicture(b)
        }
    }

    /// When anything in a work last changed: the work itself or any of its blocks.
    func lastActivity(_ w: Work) -> Date {
        blocks.lazy.filter { $0.workID == w.id && !$0.deleted }.map(\.changedAt).max().map { max($0, w.updatedAt) } ?? w.updatedAt
    }

    /// Works grouped by the top idea of the atlas they belong to (a project such as
    /// "The Moneyless World"), the most recently worked-on first; works with no idea go
    /// under nil, last. With a filter, only works that have such a piece.
    func projects(atlas: AtlasStore, _ filter: PieceFilter = .all) -> [(page: AtlasPage?, works: [Work])] {
        var groups: [String: [Work]] = [:]
        var order: [String] = []
        let recent = visibleWorks.filter { filter == .all || !blocks(in: $0.id, filter).isEmpty }.map { ($0, lastActivity($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
        for w in recent {
            var top = atlas.page(w.pageID)
            var seen: Set<String> = []
            while let p = top, let parent = atlas.page(p.parentID), !seen.contains(parent.id) {
                seen.insert(p.id); top = parent
            }
            let key = top?.id ?? ""
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(w)
        }
        return order.map { key in (atlas.page(key.isEmpty ? nil : key), groups[key] ?? []) }
            .sorted { a, b in
                if (a.page == nil) != (b.page == nil) { return a.page != nil }
                return (a.works.first.map(lastActivity) ?? .distantPast) > (b.works.first.map(lastActivity) ?? .distantPast)
            }
    }

    var lastRun: AgentRun? { runs.max { $0.startedAt < $1.startedAt } }

    /// Draws an SVG picture once per version of the block.
    func drawPicture(_ b: Block) async {
        guard let svg = b.svg else { return }
        let key = b.id + "@" + CloudDates.format(b.updatedAt)
        guard drawn[key] == nil, !drawing.contains(key) else { return }
        drawing.insert(key)
        defer { drawing.remove(key) }
        if let img = await SVGRaster.render(svg) { drawn[key] = img }
    }

    // MARK: - Owner actions

    func markLooked() {
        lastLooked = Date()
        scheduleSave()
    }

    /// Up or down; tapping the same thumb again takes it back.
    func toggleThumb(_ kind: ReactionKind, block b: Block) {
        let current = thumb(on: b)
        // Never older than the version it is about, also when this phone's clock is behind.
        let now = max(Date(), b.shownAt.addingTimeInterval(0.001))
        for r in reactions(for: b.id) where r.kind == .up || r.kind == .down {
            update(r.id) { $0.deleted = true; $0.updatedAt = now }
        }
        if current != kind { add(kind, block: b, at: now) }
        justPutAway = kind == .down && current != .down ? b : nil
        changed()
    }

    /// A double tap only ever likes.
    func like(_ b: Block) {
        if thumb(on: b) != .up { toggleThumb(.up, block: b) }
    }

    func addNote(_ text: String, block b: Block) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        guard !clean.isEmpty else { return }
        add(.note, block: b, note: clean)
        changed()
        if b.isOpen { OpenWriter.shared.rewrite(b, note: clean) }
    }

    func approve(_ b: Block) {
        let state = publishState(b)
        guard state == .draft || state == .improved else { return }
        add(.approve, block: b)
        changed()
    }

    /// Asks for the clip of a proposal, or takes that back while it is not made yet.
    func toggleFilm(_ b: Block) {
        let asked = reactions(for: b.id).filter { $0.kind == .film }
        for r in asked { update(r.id) { $0.deleted = true; $0.updatedAt = Date() } }
        if asked.isEmpty { add(.film, block: b) }
        changed()
    }

    /// Publishes a voice clip: the tap uploads this one finished clip, and then counts as the approval.
    func publishClip(_ b: Block, file: URL) async throws {
        let time = try await CloudSync.shared.uploadClip(block: b.id, file: file)
        add(.approve, block: b, at: time)
        changed()
    }

    /// Takes the block's piece out of the commons. The server confirms before anything changes here.
    func withdraw(_ b: Block) async throws {
        guard let piece = b.commonsID else { return }
        try await CloudSync.shared.call("commons_withdraw", ["p_piece": piece])
        if let i = blocks.firstIndex(where: { $0.id == b.id }) {
            blocks[i].commonsID = nil
            // Published nowhere else: a draft again, which only a new tap can publish. The server does the same.
            if b.doneURL == nil {
                blocks[i].doneAt = nil
                for r in reactions(for: b.id) where r.kind == .approve { update(r.id) { $0.deleted = true; $0.updatedAt = Date() } }
            }
        }
        changed()
    }

    /// Puts a piece the open model made on this phone into the Feed, or replaces it. It is never synced.
    func saveOpen(_ b: Block, kind: OpenKind, idea: String? = nil) {
        guard b.isOpen else { return }
        if work(b.workID) == nil {
            works.append(Work(id: b.workID, pageID: idea, title: kind.workTitle, kind: kind.workKind, summary: "Made on this iPhone with an open model.",
                              publishedURL: nil, createdAt: b.createdAt, updatedAt: b.createdAt, deleted: false))
        }
        if let i = blocks.firstIndex(where: { $0.id == b.id }) { blocks[i] = b } else { blocks.append(b) }
        scheduleSave()
    }

    /// Gives an open-model piece its picture, unless its words changed meanwhile. It keeps its place in the Feed.
    func setPicture(_ svg: String, on b: Block) {
        guard let i = blocks.firstIndex(where: { $0.id == b.id && $0.revisedAt == b.revisedAt && !$0.deleted }) else { return }
        blocks[i].svg = svg
        blocks[i].stage = .image
        // Drawn pictures are kept by this time, so it has to move.
        blocks[i].updatedAt = blocks[i].updatedAt.addingTimeInterval(0.002)
        scheduleSave()
    }

    /// A piece made on this phone is in the commons now.
    func published(_ id: String, as piece: String) {
        guard let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        blocks[i].commonsID = piece
        blocks[i].doneAt = Date()
        scheduleSave()
    }

    /// The account is gone, and with it everything it had published in the commons.
    func accountDeleted() {
        for i in blocks.indices where blocks[i].commonsID != nil {
            blocks[i].commonsID = nil
            if blocks[i].doneURL == nil { blocks[i].doneAt = nil }
        }
        authorID = nil
        scheduleSave()
    }

    private func add(_ kind: ReactionKind, block b: Block, note: String = "", at now: Date = Date()) {
        reactions.append(BlockReaction(id: newID("react"), blockID: b.id, workID: b.workID, kind: kind, note: note,
                                       createdAt: now, updatedAt: now, deleted: false, dirty: !b.isOpen))
    }

    private func update(_ id: String, _ mutate: (inout BlockReaction) -> Void) {
        guard let i = reactions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&reactions[i])
        // The agent does not know the open model's pieces, so what is said about them stays here.
        reactions[i].dirty = !reactions[i].blockID.hasPrefix(Block.openPrefix)
    }

    private func changed() {
        scheduleSave()
        onLocalChange?()
    }

    // MARK: - Sync

    var dirtyReactions: [BlockReaction] { reactions.filter(\.dirty) }

    func markPushed(_ pushed: [BlockReaction]) {
        for x in pushed { if let i = reactions.firstIndex(where: { $0.id == x.id }), reactions[i].updatedAt == x.updatedAt { reactions[i].dirty = false } }
        scheduleSave()
    }

    func markAllDirty() {
        for i in reactions.indices { reactions[i].dirty = !reactions[i].blockID.hasPrefix(Block.openPrefix) }
        scheduleSave()
    }

    func applyRemote(work r: Work) {
        if let i = works.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt >= works[i].updatedAt else { return }
            works[i] = r
        } else { works.append(r) }
        scheduleSave()
    }

    func applyRemote(block r: Block) {
        if let i = blocks.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt >= blocks[i].updatedAt else { return }
            blocks[i] = r
        } else { blocks.append(r) }
        scheduleSave()
    }

    func applyRemote(run r: AgentRun) {
        if let i = runs.firstIndex(where: { $0.id == r.id }) { runs[i] = r } else { runs.append(r) }
        if runs.count > 50 { runs = Array(runs.sorted { $0.startedAt > $1.startedAt }.prefix(50)) }
        scheduleSave()
    }

    func applyRemote(reaction r: BlockReaction) {
        if let i = reactions.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt > reactions[i].updatedAt else { return }
            reactions[i] = r
        } else { reactions.append(r) }
        scheduleSave()
    }

    // MARK: - Row mapping

    nonisolated static func work(from r: [String: Any]) -> Work? {
        guard let id = r["id"] as? String, let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        return Work(id: id, pageID: r["page_id"] as? String, title: r["title"] as? String ?? "",
                    kind: r["kind"] as? String ?? "document", summary: r["summary"] as? String ?? "",
                    publishedURL: r["published_url"] as? String, createdAt: created, updatedAt: updated,
                    deleted: r["deleted"] as? Bool ?? false,
                    cover: (r["cover"] as? String).flatMap { SVGCheck.isSafe($0) ? $0 : nil })
    }

    nonisolated static func run(from r: [String: Any]) -> AgentRun? {
        guard let id = r["id"] as? String, let started = CloudDates.parse(r["started_at"] as? String) else { return nil }
        return AgentRun(id: id, startedAt: started, finishedAt: CloudDates.parse(r["finished_at"] as? String))
    }

    nonisolated static func block(from r: [String: Any]) -> Block? {
        guard let id = r["id"] as? String, let workID = r["work_id"] as? String,
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        let history = (r["history"] as? [[String: Any]] ?? []).compactMap { v -> BlockVersion? in
            guard let at = CloudDates.parse(v["at"] as? String), let body = v["body"] as? String else { return nil }
            return BlockVersion(at: at, body: body)
        }
        let svg = (r["svg"] as? String).flatMap { SVGCheck.isSafe($0) ? $0 : nil }
        let image = (r["image"] as? String).flatMap { $0.hasPrefix("data:image/png;base64,") || $0.hasPrefix("data:image/jpeg;base64,") ? $0 : nil }
        return Block(id: id, workID: workID, parentID: r["parent_id"] as? String,
                     position: (r["position"] as? NSNumber)?.doubleValue ?? 0, title: r["title"] as? String ?? "",
                     stage: BlockStage(rawValue: r["stage"] as? String ?? "") ?? .text, body: r["body"] as? String ?? "",
                     revisedAt: CloudDates.parse(r["revised_at"] as? String) ?? created, history: history, image: image,
                     caption: r["caption"] as? String ?? "", action: BlockAction(rawValue: r["action"] as? String ?? "") ?? .share,
                     actionTo: r["action_to"] as? String ?? "", doneAt: CloudDates.parse(r["done_at"] as? String),
                     doneURL: r["done_url"] as? String, journalIDs: r["journal_ids"] as? [String] ?? [],
                     createdAt: created, updatedAt: updated, deleted: r["deleted"] as? Bool ?? false, svg: svg,
                     video: (r["video"] as? String).flatMap { ClipStore.isSafe($0) ? $0 : nil },
                     clip: ClipSpec(row: r["clip"]), commonsID: r["commons_id"] as? String,
                     surfacedAt: CloudDates.parse(r["surfaced_at"] as? String))
    }

    nonisolated static func reaction(from r: [String: Any]) -> BlockReaction? {
        guard let id = r["id"] as? String, let blockID = r["block_id"] as? String,
              let kind = ReactionKind(rawValue: r["kind"] as? String ?? ""),
              let created = CloudDates.parse(r["created_at"] as? String),
              let updated = CloudDates.parse(r["updated_at"] as? String) else { return nil }
        return BlockReaction(id: id, blockID: blockID, workID: r["work_id"] as? String ?? "", kind: kind,
                             note: r["note"] as? String ?? "", createdAt: created, updatedAt: updated,
                             deleted: r["deleted"] as? Bool ?? false, dirty: false)
    }

    nonisolated static func row(from x: BlockReaction, user: String?) -> [String: Any] {
        var r: [String: Any] = ["id": x.id, "block_id": x.blockID, "work_id": x.workID, "kind": x.kind.rawValue,
                                "note": x.note, "created_at": CloudDates.format(x.createdAt),
                                "updated_at": CloudDates.format(x.updatedAt), "deleted": x.deleted]
        if let user { r["user_id"] = user }
        return r
    }

    /// For the local view: blocks as the website reads them.
    nonisolated static func row(from b: Block) -> [String: Any] {
        ["id": b.id, "work_id": b.workID, "parent_id": b.parentID.map { $0 as Any } ?? NSNull(), "position": b.position,
         "title": b.title, "stage": b.stage.rawValue, "body": b.body, "revised_at": CloudDates.format(b.revisedAt),
         "history": b.history.map { ["at": CloudDates.format($0.at), "body": $0.body] },
         "image": b.image.map { $0 as Any } ?? NSNull(), "svg": b.svg.map { $0 as Any } ?? NSNull(),
         "video": b.video.map { $0 as Any } ?? NSNull(), "clip": b.clip.map { $0.row as Any } ?? NSNull(), "caption": b.caption, "action": b.action.rawValue,
         "action_to": b.actionTo, "done_at": b.doneAt.map { CloudDates.format($0) as Any } ?? NSNull(),
         "surfaced_at": CloudDates.format(b.shownAt), "done_url": b.doneURL.map { $0 as Any } ?? NSNull(), "commons_id": b.commonsID.map { $0 as Any } ?? NSNull(), "journal_ids": b.journalIDs,
         "created_at": CloudDates.format(b.createdAt), "updated_at": CloudDates.format(b.updatedAt), "deleted": b.deleted]
    }

    nonisolated static func row(from w: Work) -> [String: Any] {
        ["id": w.id, "page_id": w.pageID.map { $0 as Any } ?? NSNull(), "title": w.title, "kind": w.kind,
         "summary": w.summary, "published_url": w.publishedURL.map { $0 as Any } ?? NSNull(),
         "created_at": CloudDates.format(w.createdAt), "updated_at": CloudDates.format(w.updatedAt), "deleted": w.deleted,
         "cover": w.cover.map { $0 as Any } ?? NSNull()]
    }

    nonisolated static func row(from r: AgentRun) -> [String: Any] {
        ["id": r.id, "started_at": CloudDates.format(r.startedAt),
         "finished_at": r.finishedAt.map { CloudDates.format($0) as Any } ?? NSNull()]
    }
}

/// The same rule as the database check in supabase/migrations/20261220140000_blocks_svg.sql:
/// only shapes and text; nothing that runs code or loads from elsewhere.
enum SVGCheck {
    nonisolated static func isSafe(_ svg: String) -> Bool {
        guard svg.count <= 60_000,
              svg.range(of: #"^\s*<svg[\s>]"#, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        let stripped = svg.replacingOccurrences(of: #"xmlns(:xlink)?\s*=\s*"http://www\.w3\.org/[0-9]{4}/(svg|xlink)""#,
                                                with: "", options: [.regularExpression, .caseInsensitive])
        return stripped.range(of: #"(<script|<foreignobject|<iframe|<image|<use|<a[\s>]|<style|javascript:|https?:|data:|\son[a-z]+\s*=)"#,
                              options: [.regularExpression, .caseInsensitive]) == nil
    }

    /// Width / height from the viewBox, for laying the picture out before it is drawn.
    nonisolated static func aspect(_ svg: String) -> CGFloat {
        guard let r = svg.range(of: #"viewBox\s*=\s*"[-\d.]+[\s,]+[-\d.]+[\s,]+([\d.]+)[\s,]+([\d.]+)""#, options: .regularExpression) else { return 16 / 9 }
        let nums = svg[r].split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard nums.count >= 4, nums[3] > 0 else { return 16 / 9 }
        return CGFloat(nums[2] / nums[3])
    }
}

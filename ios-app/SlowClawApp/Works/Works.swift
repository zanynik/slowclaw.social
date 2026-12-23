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
    /// A cover drawing (SVG) made by the agent; the work's thumbnail in Spaces.
    var cover: String? = nil
}

/// One run of the scheduled works agent, written by the agent; the app only reads it.
struct AgentRun: Codable, Identifiable, Hashable {
    var id: String
    var startedAt: Date
    var finishedAt: Date?
    var summary: String
    var sessionURL: String?

    /// Only links into Claude's own sessions are opened.
    var safeSessionURL: URL? {
        guard let s = sessionURL, s.hasPrefix("https://claude.ai/code/session_") else { return nil }
        return URL(string: s)
    }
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

    /// Every version of the body, oldest first, ending with the current one.
    var versions: [BlockVersion] { history + [BlockVersion(at: revisedAt, body: body)] }
    /// When anything about the block last changed, for the feed's order.
    var changedAt: Date { max(revisedAt, updatedAt) }
    var safeDoneURL: URL? {
        guard let s = doneURL, s.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: s)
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

/// Which words of a block arrived when: walks the versions oldest first and stamps each word
/// with the version that added it. Words that stay keep their first stamp.
enum BlockDiff {
    struct Piece: Equatable {
        var text: String
        var at: Date
    }

    nonisolated static func tokens(_ s: String) -> [String] {
        // A word with the spaces after it, so pieces join back into the exact text.
        var out: [String] = []
        var current = ""
        var inSpace = false
        for ch in s {
            let space = ch.isWhitespace
            if !space && inSpace { out.append(current); current = ""; inSpace = false }
            if space { inSpace = true }
            current.append(ch)
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    nonisolated static func attribute(_ versions: [BlockVersion]) -> [Piece] {
        guard let first = versions.first else { return [] }
        var words: [(String, Date)] = tokens(first.body).map { ($0, first.at) }
        for v in versions.dropFirst() {
            let next = tokens(v.body)
            let old = words.map { $0.0.trimmingCharacters(in: .whitespacesAndNewlines) }
            let new = next.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            // Trim what is the same at both ends; edits are usually local.
            var start = 0
            while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
            var endOld = old.count, endNew = new.count
            while endOld > start, endNew > start, old[endOld - 1] == new[endNew - 1] { endOld -= 1; endNew -= 1 }
            var stamps = [Date](repeating: v.at, count: next.count)
            for k in 0..<start { stamps[k] = words[k].1 }
            for k in 0..<(new.count - endNew) { stamps[endNew + k] = words[endOld + k].1 }
            let a = Array(old[start..<endOld]), b = Array(new[start..<endNew])
            if !a.isEmpty, !b.isEmpty, a.count * b.count <= 1_000_000 {
                for (i, j) in lcsPairs(a, b) { stamps[start + j] = words[start + i].1 }
            }
            words = zip(next, stamps).map { ($0, $1) }
        }
        var pieces: [Piece] = []
        for (w, at) in words {
            if let last = pieces.last, last.at == at { pieces[pieces.count - 1].text += w } else { pieces.append(Piece(text: w, at: at)) }
        }
        return pieces
    }

    /// Index pairs (in a, in b) of a longest common subsequence.
    nonisolated static func lcsPairs(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        let n = a.count, m = b.count
        var t = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if a[i] == b[j] { pairs.append((i, j)); i += 1; j += 1 } else if t[i + 1][j] >= t[i][j + 1] { i += 1 } else { j += 1 }
        }
        return pairs
    }
}

/// How fresh a piece of text is, for highlighting.
enum Freshness: Int {
    case today, recent, older

    nonisolated static func of(_ at: Date, now: Date = Date(), since: Date? = nil) -> Freshness {
        if let since { return at > since ? .today : .older }
        let age = now.timeIntervalSince(at)
        if age < 86_400 { return .today }
        if age < 3 * 86_400 { return .recent }
        return .older
    }
}

@MainActor
final class WorksStore: ObservableObject {
    static let shared = WorksStore()

    @Published private(set) var works: [Work] = []
    @Published private(set) var blocks: [Block] = []
    @Published private(set) var reactions: [BlockReaction] = []
    @Published private(set) var runs: [AgentRun] = []
    /// When the owner last opened the feed: "new since I last looked".
    @Published private(set) var lastLooked: Date?
    var onLocalChange: (@MainActor () -> Void)?
    private var saveTask: Task<Void, Never>?
    private var imageCache: [String: UIImage] = [:]
    private var pieceCache: [String: [BlockDiff.Piece]] = [:]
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

    var visibleWorks: [Work] { works.filter { !$0.deleted }.sorted { $0.updatedAt > $1.updatedAt } }

    func work(_ id: String?) -> Work? {
        guard let id else { return nil }
        return works.first { $0.id == id && !$0.deleted }
    }

    /// The feed: every block, most recently changed first.
    var feed: [Block] {
        blocks.filter { b in !b.deleted && work(b.workID) != nil }.sorted { $0.changedAt > $1.changedAt }
    }

    func blocks(in workID: String) -> [Block] {
        blocks.filter { $0.workID == workID && !$0.deleted }.sorted { $0.position == $1.position ? $0.createdAt < $1.createdAt : $0.position < $1.position }
    }

    func reactions(for blockID: String) -> [BlockReaction] {
        reactions.filter { $0.blockID == blockID && !$0.deleted }.sorted { $0.createdAt < $1.createdAt }
    }

    /// The owner's current thumb on a block, if any.
    func thumb(for blockID: String) -> ReactionKind? {
        reactions(for: blockID).last { $0.kind == .up || $0.kind == .down }?.kind
    }

    func approved(_ blockID: String) -> Bool { reactions(for: blockID).contains { $0.kind == .approve } }

    var newSinceLastLook: Int {
        guard let lastLooked else { return feed.count }
        return feed.filter { $0.changedAt > lastLooked }.count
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
    /// under nil, last.
    func projects(atlas: AtlasStore) -> [(page: AtlasPage?, works: [Work])] {
        var groups: [String: [Work]] = [:]
        var order: [String] = []
        let recent = visibleWorks.map { ($0, lastActivity($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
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

    /// The block's words, each stamped with when it arrived.
    func pieces(for b: Block) -> [BlockDiff.Piece] {
        let key = b.id + "@" + CloudDates.format(b.updatedAt) + "@" + CloudDates.format(b.revisedAt)
        if let cached = pieceCache[key] { return cached }
        let p = BlockDiff.attribute(b.versions)
        pieceCache[key] = p
        return p
    }

    // MARK: - Owner actions

    func markLooked() {
        lastLooked = Date()
        scheduleSave()
    }

    /// Up or down; tapping the same thumb again takes it back.
    func toggleThumb(_ kind: ReactionKind, block b: Block) {
        let current = thumb(for: b.id)
        let now = Date()
        for r in reactions(for: b.id) where r.kind == .up || r.kind == .down {
            update(r.id) { $0.deleted = true; $0.updatedAt = now }
        }
        if current != kind { add(kind, block: b) }
        changed()
    }

    func addNote(_ text: String, block b: Block) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        guard !clean.isEmpty else { return }
        add(.note, block: b, note: clean)
        changed()
    }

    func approve(_ b: Block) {
        guard !approved(b.id) else { return }
        add(.approve, block: b)
        changed()
    }

    private func add(_ kind: ReactionKind, block b: Block, note: String = "") {
        let now = Date()
        reactions.append(BlockReaction(id: newID("react"), blockID: b.id, workID: b.workID, kind: kind, note: note,
                                       createdAt: now, updatedAt: now, deleted: false, dirty: true))
    }

    private func update(_ id: String, _ mutate: (inout BlockReaction) -> Void) {
        guard let i = reactions.firstIndex(where: { $0.id == id }) else { return }
        mutate(&reactions[i])
        reactions[i].dirty = true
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
        for i in reactions.indices { reactions[i].dirty = true }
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
        return AgentRun(id: id, startedAt: started, finishedAt: CloudDates.parse(r["finished_at"] as? String),
                        summary: r["summary"] as? String ?? "", sessionURL: r["session_url"] as? String)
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
                     video: (r["video"] as? String).flatMap { ClipStore.isSafe($0) ? $0 : nil })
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
         "video": b.video.map { $0 as Any } ?? NSNull(), "caption": b.caption, "action": b.action.rawValue,
         "action_to": b.actionTo, "done_at": b.doneAt.map { CloudDates.format($0) as Any } ?? NSNull(),
         "done_url": b.doneURL.map { $0 as Any } ?? NSNull(), "journal_ids": b.journalIDs,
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
         "finished_at": r.finishedAt.map { CloudDates.format($0) as Any } ?? NSNull(),
         "summary": r.summary, "session_url": r.sessionURL.map { $0 as Any } ?? NSNull()]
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

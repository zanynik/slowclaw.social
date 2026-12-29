import SwiftUI

/// What is new in a piece since the owner published it, or else since they last saw it in the Feed.
struct PieceChanges {
    /// The text now, in sentences. Joined they are the text again, line breaks included.
    let parts: [(text: String, isNew: Bool)]
    /// Sentences that are gone.
    let removed: Int
    let before: String

    init?(from old: String, to new: String) {
        let a = Self.sentences(old), b = Self.sentences(new)
        let key = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        let difference = b.map(key).difference(from: a.map(key))
        let added = Set(difference.insertions.compactMap { change -> Int? in
            if case .insert(let i, _, _) = change { return i } else { return nil }
        })
        guard !difference.isEmpty else { return nil }
        parts = b.enumerated().map { ($1, added.contains($0) && !key($1).isEmpty) }
        // A sentence that was changed is one taken out and one put in.
        removed = max(0, difference.removals.count - added.count)
        before = old
    }

    var hasNew: Bool { parts.contains { $0.isNew } }
    /// So much is new that marking it would mark everything.
    var isRewrite: Bool {
        let all = parts.reduce(0) { $0 + $1.text.count }
        return parts.filter(\.isNew).reduce(0) { $0 + $1.text.count } * 10 > all * 7
    }

    /// Line by line, and in a line sentence by sentence, each with the space after it. As in web/app.js.
    static func sentences(_ text: String) -> [String] {
        let pattern = #"[^.!?…\n]*[.!?…]+["”’')\]]*\s*|[^.!?…\n]+\s*|\s+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [text] }
        let whole = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { whole.substring(with: $0.range) }
    }

    /// The new sentences only, with a dotted line where something unchanged was left out.
    var onlyNew: AttributedString {
        var out = AttributedString(), gap = false
        for (i, part) in parts.enumerated() {
            guard part.isNew else { gap = !out.characters.isEmpty; continue }
            if gap { out += AttributedString("\n⋯\n"); gap = false }
            let ends = i + 1 == parts.count || !parts[i + 1].isNew
            out += Self.marked(ends ? part.text.trimmingCharacters(in: .whitespacesAndNewlines) : part.text)
        }
        return out
    }

    /// The whole text with the new sentences marked.
    var whole: AttributedString {
        parts.reduce(into: AttributedString()) { $0 += $1.isNew && !isRewrite ? Self.marked($1.text) : AttributedString($1.text) }
    }

    /// Like a marker pen. The space after a sentence stays plain.
    private static func marked(_ text: String) -> AttributedString {
        let end = text.lastIndex { !$0.isWhitespace }.map { text.index(after: $0) } ?? text.startIndex
        var words = AttributedString(String(text[..<end]))
        words.backgroundColor = Color.yellow.opacity(0.32)
        return words + AttributedString(String(text[end...]))
    }

    /// The version that a new one is compared with. Published: the one that was public after the tap. Else the last one that was
    /// there when the Feed was looked at, or simply the one before.
    static func base(of versions: [BlockVersion], publishedAt: Date?, looks: [Date]) -> BlockVersion? {
        let earlier = versions.dropLast()
        if let publishedAt { return earlier.last { $0.at <= publishedAt } }
        for i in earlier.indices.reversed() where looks.contains(where: { $0 >= versions[i].at && $0 < versions[i + 1].at }) { return versions[i] }
        return earlier.last
    }
}

extension WorksStore {
    /// Nil when nothing changed that the owner does not know yet.
    func changes(of b: Block) -> PieceChanges? { base(of: b).flatMap { PieceChanges(from: $0.body, to: b.body) } }

    private func base(of b: Block) -> BlockVersion? {
        guard !b.isIdea, !b.history.isEmpty else { return nil }
        guard b.isPublished else { return b.isRenewed ? PieceChanges.base(of: b.versions, publishedAt: nil, looks: looks) : nil }
        guard publishState(b) == .improved else { return nil }
        let tap = reactions(for: b.id).filter { $0.kind == .approve }.map(\.updatedAt).max()
        return (tap ?? b.doneAt).flatMap { PieceChanges.base(of: b.versions, publishedAt: $0, looks: []) }
    }

    /// What led to the new version, as far as it is known.
    func reason(for b: Block) -> String? {
        guard let base = base(of: b) else { return nil }
        let said = reactions(for: b.id).filter { $0.createdAt > base.at && $0.createdAt <= b.revisedAt }
        if let note = said.last(where: { $0.kind == .note })?.note {
            return "After your comment: “\(note.count > 120 ? String(note.prefix(120)) + "…" : note)”"
        }
        let entries = b.journalIDs.compactMap { Store.shared.journal($0) }.filter { !$0.deleted && $0.createdAt > base.at }
        if let entry = entries.max(by: { $0.createdAt < $1.createdAt }) {
            return "After your journal on " + entry.createdAt.formatted(.dateTime.day().month(.wide))
        }
        return nil
    }
}

/// Above a changed text: since when, and why.
struct ChangesHeader: View {
    @EnvironmentObject private var works: WorksStore
    let block: Block
    let changes: PieceChanges

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label((changes.isRewrite ? "Mostly rewritten" : changes.hasNew ? "What changed" : "Shortened") + (block.isPublished ? " since you published it" : " since you last saw it"),
                  systemImage: "pencil.line")
                .font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
            if let reason = works.reason(for: block) { Text(reason).font(.caption).foregroundStyle(.secondary) }
            if changes.removed > 0, !changes.isRewrite {
                Text(changes.removed == 1 ? "One sentence was taken out." : "\(changes.removed) sentences were taken out.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

import Foundation

/// What is going on when a new entry comes in: the ideas it touches as they stood before it, and the books and essay series that
/// grow. The entry is read against this first, so that what is made from it moves something forward: it takes a thought further, gives a
/// book a point it lacks, or opens a new topic. What only says again what is here makes nothing.
struct OpenGoing: Equatable {
    struct Item: Equatable {
        enum Kind: String { case idea, book, series }
        var kind: Kind
        /// Of the idea or the collection.
        var id: String
        var title: String
        var summary: String
        /// An idea that this entry has just opened.
        var isNew = false
        /// Where the thinking stood before this entry.
        var held: String? = nil
        /// What was said about the idea before, with the day, or the chapters of a book.
        var parts: [String] = []
        /// What a book still lacks.
        var gaps: String? = nil
    }
    var items: [Item]

    /// Numbered from 1, for the question what to make.
    var text: String {
        guard !items.isEmpty else { return "<going-on>\nNothing yet.\n</going-on>" }
        return "<going-on>\n" + items.enumerated().map { n, x in
            var lines = ["\(n + 1) | \(x.kind.rawValue)\(x.isNew ? ", opened by this entry, nothing was there before" : "") | \(x.title)"]
            // Its summary was written from the entry, and would look like something known.
            if !x.summary.isEmpty, !x.isNew { lines.append(x.summary) }
            if let held = x.held, !held.isEmpty { lines.append("Held before this entry: " + held) }
            if !x.parts.isEmpty { lines.append((x.kind == .idea ? "Said before:\n- " : "Chapters so far:\n- ") + x.parts.joined(separator: "\n- ")) }
            if let gaps = x.gaps, !gaps.isEmpty { lines.append("Still missing: " + gaps) }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n</going-on>"
    }

    /// For the editor, who sees the entry and would take what was said before for invented.
    func known(_ p: OpenPrompt.Plan) -> String {
        guard let n = p.moves, items.indices.contains(n), !items[n].isNew else { return "" }
        let x = items[n]
        let said = [x.summary, x.held ?? ""] + (x.kind == .idea ? x.parts : [])
        return "\n\nSaid before, so not invented: \(x.title). " + said.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// What the writer has to know about the place of the piece. Empty for a thought that stands for itself.
    func wish(_ p: OpenPrompt.Plan) -> String {
        guard let n = p.moves, items.indices.contains(n), !items[n].isNew else { return "" }
        let x = items[n]
        return " It goes on with the \(x.kind == .series ? "essay series" : x.kind.rawValue) \"\(x.title)\"" + (p.adds.isEmpty ? "." : " and adds: \(p.adds).")
            + " Write only what is new there and do not tell the rest again, but a stranger must still understand it by itself."
    }
}

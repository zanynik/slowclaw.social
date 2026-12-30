import Foundation

/// A new entry can change what an older piece says. When the thinking behind a piece has really moved, the open model writes the
/// changed version. It takes the place of the old one in the Feed, marked "Updated" with the new sentences highlighted, and the old
/// text stays in the piece's history. What is published stays as it is until the owner taps Update.
enum OpenRenewal {
    /// Most entries change no piece. More than this a day would make the Feed restless.
    static let perDay = 2

    static let rules = OpenPrompt.shared + """
    \n
    You also get older pieces that were made from this person's journal, on the ideas the new entry touches. Decide whether the new \
    entry changes one of them.
    - Usually it changes none, and null is a good answer. Choose a piece only when the thinking behind it has really moved: the \
    entry takes back or corrects what the piece claims, answers what it leaves open, or adds the point it was missing, so that \
    someone who read the old version would notice. The same thought again, another example, a mood or better wording is no reason.
    - At most one piece: the one that is now most out of date. One marked [liked] only when the entry changes its very point.
    - Write that piece as it should read now, whole. Keep its title, its opening and every sentence that still holds, word for word. \
    Change only the passage that the entry bears on, and take out what the person no longer holds: no sentence may stand that goes against the new point, so when the point has turned round, title and opening turn with it. Write in the same voice and form, at about the same length: a post stays under 120 \
    words, a piece under 350.
    - The piece speaks to a stranger. Never mention the entry, the older version, or that something was changed, unless the change \
    of mind is itself the point.
    - what: one short sentence to the person on what is different now.
    Answer with JSON only: {"piece": null} or {"piece": 1, "what": "...", "title": "...", "body": "the whole piece, with \\n\\n between paragraphs"}
    """

    /// Pieces that a new entry may change: written ones on the same ideas, that the owner did not turn down. `steps` are the entries on those ideas.
    static func candidates(_ blocks: [Block], entry: Journal, steps: Set<String>, isDown: (Block) -> Bool) -> [Block] {
        Array(blocks.filter { b in
            guard b.isOpen, !b.deleted, !b.isIdea, let kind = OpenKind(workID: b.workID), [.piece, .post].contains(kind) else { return false }
            return b.revisedAt < entry.createdAt && !b.journalIDs.contains(entry.id) && !steps.isDisjoint(with: b.journalIDs) && !isDown(b)
        }.sorted { $0.revisedAt > $1.revisedAt }.prefix(6))
    }

    static func material(_ pieces: [Block], verdict: (Block) -> String) -> String {
        "<older-pieces>\n" + pieces.enumerated().map { n, b in
            "\(n + 1) | \(OpenKind(workID: b.workID)?.rawValue ?? "piece") | \(b.revisedAt.formatted(.iso8601.year().month().day())) | \(b.title)\(verdict(b))\n\(b.body)"
        }.joined(separator: "\n\n") + "\n</older-pieces>"
    }

    /// Nil when no piece changes, or when the answer is not usable: then every piece stays as it is.
    static func answer(_ text: String, pieces: [Block]) -> (piece: Block, draft: OpenPrompt.Draft)? {
        guard let n = (OpenPrompt.json(text)?["piece"] as? NSNumber)?.intValue, n >= 1, n <= pieces.count,
              let kind = OpenKind(workID: pieces[n - 1].workID), var d = OpenPrompt.draft(text, kind: kind, entry: "") else { return nil }
        let old = pieces[n - 1]
        if d.title.isEmpty { d.title = old.title }
        // Something must be new in it, and it must still be about as long.
        guard isChange(d.body, of: old.body) else { return nil }
        return (old, d)
    }

    static func isChange(_ new: String, of old: String) -> Bool {
        PieceChanges(from: old, to: new)?.hasNew == true && new.count * 2 > old.count
    }

    static func mayRenew(_ earlier: [Date], now: Date) -> Bool {
        earlier.filter { now.timeIntervalSince($0) < 86_400 }.count < perDay
    }
}

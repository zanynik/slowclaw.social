import Foundation

/// The Feed moves on without a new entry: every few hours the open model looks through a few of the older ideas, and brings one
/// thing back when it is good. It connects two ideas, takes up an old thought again, improves an older piece or asks what is still open.
/// The phone picks the ideas, by turns, so that every idea gets its look and nothing is asked twice about the same ones.
enum OpenQuiet {
    static let every: TimeInterval = 3 * 3600
    /// Extra things a day, on top of what new entries give.
    static let perDay = 3
    static let afterFailure: TimeInterval = 1800

    /// `entry`: when an entry was last read, which has just moved the Feed. `made`: when earlier looks brought something.
    static func isDue(now: Date, looked: Date?, tried: Date?, entry: Date?, made: [Date]) -> Bool {
        if let tried, now.timeIntervalSince(tried) < afterFailure { return false }
        if [looked, entry].contains(where: { $0.map { now.timeIntervalSince($0) < every } ?? false }) { return false }
        return made.filter { now.timeIntervalSince($0) < 86_400 }.count < perDay
    }

    struct Idea: Equatable { var id: String; var entries: Int; var newest: Date }

    /// Whose turn it is: ideas never looked at first, those with the most entries leading, then the ones whose look is longest ago.
    /// An idea rests three days after a look, and a week when nothing was said about it since.
    static func turn(_ ideas: [Idea], looked: [String: Date], now: Date) -> [String] {
        ideas.filter { i in
            guard i.entries > 0 else { return false }
            guard let last = looked[i.id] else { return true }
            return now.timeIntervalSince(last) > (i.newest > last ? 3 : 7) * 86_400
        }.sorted { a, b in
            let x = looked[a.id] ?? .distantPast, y = looked[b.id] ?? .distantPast
            return x != y ? x < y : a.entries != b.entries ? a.entries > b.entries : a.id < b.id
        }.map(\.id)
    }

    /// The first, the last and what lies between, from a list in order.
    static func spread<T>(_ all: [T], _ count: Int) -> [T] {
        guard all.count > count, count > 1 else { return Array(all.prefix(count)) }
        return (0..<count).map { all[$0 * (all.count - 1) / (count - 1)] }
    }

    /// Stands in front of the material, since the shared rules speak of a new entry.
    static let today = "Nothing new was said today: there is no new entry. This is a look back at ideas the person already has, with some of their earlier entries, numbered."

    static func rules(_ kinds: [OpenKind], improve: Bool, ask: Bool) -> String {
        var ways: [String] = []
        if !kinds.isEmpty {
            ways.append("""
            make: something new from what the person already said. Either two of the ideas meet in a way that they have not said themselves \
            but would recognise at once, because their own words carry both sides; or an old thought deserves another look, because it is strong and nothing \
            was made of it yet. Name the numbers of the entries it stands on. The forms: \(kinds.map(form).joined(separator: "; ")).
            {"do": "make", "form": "...", "point": "one sentence: which thought, and what it says", "about": "the project or situation it was said about, in 2 to 8 plain words, or empty when it holds for anyone's life", "entries": [1, 4]}
            """)
        }
        if improve {
            ways.append("""
            improve: one of the older pieces misses the very point that the entries or the thinking now hold, or claims what the person no longer thinks. \
            Better wording is no reason. One marked [liked] only when its point itself is out of date.
            {"do": "improve", "piece": 1, "point": "one sentence: what it has to say now", "entries": [2]}
            """)
        }
        if ask {
            ways.append("""
            ask: a question that is really open in one idea, and whose answer would move it. Specific to what they said, answerable by talking for two minutes, one sentence, \
            in the language of their entries, spoken to them as "you". Not what an entry already answers, not "how do you feel about", nothing asked before.
            {"do": "ask", "question": "..."}
            """)
        }
        return OpenPrompt.shared + """
        \n
        You bring at most one thing back to the person. It must be worth interrupting them for: they should think "yes, that is what I meant" or "I had forgotten this". \
        Often nothing is, and nothing is a good answer. Never repeat what was already made, also not in another form or with other words. Never join two ideas only because they share a word. \
        Leave out what was only about a day, a plan or a mood.
        Choose one of these:
        - \(ways.joined(separator: "\n- "))
        - nothing: {"do": "nothing"}
        Answer with that JSON only. Do not write the thing itself yet.
        """
    }

    private static func form(_ k: OpenKind) -> String {
        switch k {
        case .piece: return "piece, a passage of 100 to 350 words, for two ideas that meet or a thought that needs room"
        case .post: return "post, 30 to 120 words that stand alone"
        case .card: return "card, in their words: " + OpenPrompt.cardTest
        case .story: return "story, a thought with a turn that 4 to 6 simple pictures can tell"
        case .told: return "told, a thought told back to the person by a calm voice with pictures and one comparison, for one they circle around"
        case .clip: return ""
        }
    }

    enum Choice: Equatable {
        case make(OpenPrompt.Plan, entries: [Int])
        case improve(piece: Int, point: String, entries: [Int])
        case ask(String)
        case nothing
    }

    /// Nil when the answer cannot be read. The numbers come back counted from 0. A choice that was not offered is nothing.
    static func choice(_ answer: String, kinds: [OpenKind], entries: Int, pieces: Int, ask: Bool) -> Choice? {
        guard let v = OpenPrompt.json(answer), let what = v["do"] as? String else { return nil }
        let point = (v["point"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var used: [Int] = []
        for n in (v["entries"] as? [NSNumber] ?? []).map(\.intValue) where n >= 1 && n <= entries && !used.contains(n - 1) { used.append(n - 1) }
        switch what {
        case "make":
            guard let k = OpenKind(rawValue: v["form"] as? String ?? ""), k != .clip, kinds.contains(k), !point.isEmpty, !used.isEmpty,
                  let plan = OpenPrompt.fitting(.init(kind: k, point: point, about: OpenPrompt.about(v)), allowed: kinds) else { return .nothing }
            return .make(plan, entries: used)
        case "improve":
            guard let n = (v["piece"] as? NSNumber)?.intValue, n >= 1, n <= pieces, !point.isEmpty else { return .nothing }
            return .improve(piece: n - 1, point: point, entries: used)
        case "ask":
            let q = (v["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard ask, q.count > 10, q.count <= 300 else { return .nothing }
            return .ask(q)
        default: return .nothing
        }
    }

    /// Written pieces on these ideas that the owner did not turn down, the oldest first. One that is only days old was just thought through.
    static func improvable(_ blocks: [Block], steps: Set<String>, now: Date, isDown: (Block) -> Bool) -> [Block] {
        Array(blocks.filter { b in
            guard b.isOpen, !b.deleted, !b.isIdea, let kind = OpenKind(workID: b.workID), [.piece, .post].contains(kind) else { return false }
            return now.timeIntervalSince(b.revisedAt) > 2 * 86_400 && !steps.isDisjoint(with: b.journalIDs) && !isDown(b)
        }.sorted { $0.revisedAt < $1.revisedAt }.prefix(4))
    }

    /// The words of the request that writes the improved piece.
    static func change(_ b: Block, point: String) -> String {
        """
        \n
        This \(OpenKind(workID: b.workID)?.rawValue ?? "piece") was made before:
        <current>
        \(b.title)

        \(b.body)
        </current>
        Write it as it should read now: \(point)
        Keep every sentence that still holds, word for word, and about the same length. But when the point has turned round, title, opening and ending turn with it, \
        and old sentences stay only where they serve the new point: none may go against it. Do not repeat the title in the body. \
        It speaks to a stranger: never mention an older version or that something was changed.
        """
    }
}

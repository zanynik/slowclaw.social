import Foundation

// Voice clips: short podcast-style pieces of a recording, in the owner's own voice, with the words
// moving along and soft music underneath. The works agent (docs/works-agent.md) only sees text, so
// it names the passage and the mood. This phone has the audio: it finds the words, cuts and renders.

enum ClipMood: String, Codable, CaseIterable {
    case calm, warm, bright, wonder, tense, none
}

/// `blocks.clip`: which passage to cut, written by the agent.
/// Same rule as the check in supabase/migrations/20261225020000_blocks_clip.sql.
struct ClipSpec: Codable, Hashable, Sendable {
    var journalID: String
    /// Passages as they stand in the entry, in the order they are to be heard.
    var quotes: [String]
    var mood: ClipMood
    /// For a clip with pictures (`Block.pictures`): the words at which each picture after the first comes up.
    var cues: [String]?
    /// Told by a computer voice instead: the sound file of each quote (`MadeFiles`), one per picture. Only on this iPhone.
    var spoken: [String]?

    init(journalID: String, quotes: [String], mood: ClipMood, cues: [String]? = nil, spoken: [String]? = nil) {
        self.journalID = journalID; self.quotes = quotes; self.mood = mood; self.cues = cues; self.spoken = spoken
    }

    init?(row: Any?) {
        guard let r = row as? [String: Any], let id = r["journal_id"] as? String, !id.isEmpty,
              let quotes = r["quotes"] as? [String], (1...8).contains(quotes.count),
              quotes.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              quotes.reduce(0, { $0 + $1.count }) <= 6000 else { return nil }
        self.init(journalID: id, quotes: quotes, mood: ClipMood(rawValue: r["mood"] as? String ?? "") ?? .calm,
                  cues: r["cues"] as? [String])
    }

    var row: [String: Any] {
        var r: [String: Any] = ["journal_id": journalID, "quotes": quotes, "mood": mood.rawValue]
        r["cues"] = cues
        return r
    }
}

/// Finds an edited passage among the timed words of a recording. The passage is what should be heard:
/// words that were left out of it, such as a stumble, a filler or a line said twice, are skipped, and
/// a few may be spelled differently. The order is the same.
enum ClipAligner {
    /// Letters and digits only, so "Don't," and "dont" are the same word.
    static func key(_ s: Substring) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static let fillers: Set<String> = ["um", "umm", "uh", "uhm", "uhh", "er", "erm", "hm", "hmm", "mm", "mhm", "ah"]

    struct Match: Equatable {
        /// The passage's own words, with their punctuation.
        var words: [String]
        /// For each word, the timed word it was heard as. The first and last always have one.
        var spoken: [Int?]
    }

    static func find(_ passage: String, in transcript: TimedTranscript) -> Match? {
        var words: [String] = [], keys: [String] = []
        for piece in passage.split(whereSeparator: \.isWhitespace) {
            let k = key(piece)
            if !k.isEmpty { words.append(String(piece)); keys.append(k) }
            else if !words.isEmpty { words[words.count - 1] += " " + piece }  // a dash on its own
        }
        var heard: [(key: String, word: Int)] = []
        for (i, w) in transcript.words.enumerated() {
            for piece in w.text.split(whereSeparator: \.isWhitespace) {
                let k = key(piece)
                if !k.isEmpty, !fillers.contains(k) || keys.contains(k) { heard.append((k, i)) }
            }
        }
        let m = keys.count, n = heard.count
        guard (3...600).contains(m), n > 0, n <= 60_000 else { return nil }

        // The best way to lay the whole passage over any stretch of the transcript. Starting to skip
        // heard words is dear and going on is cheap, so a whole line can be left out, but the words
        // are not picked from here and there. On a tie the later take wins: people repeat to do better.
        let same = 40, differ = -25, missing = -25, skip = -62, skipMore = -2, never = Int.min / 2
        // How each cell was reached: 1 = both words, 2 = passage word not heard; +4 = after skipping
        // up to there; +8 = skipping here went on from the word before.
        var steps = [UInt8](repeating: 0, count: (m + 1) * (n + 1))
        var placed = [Int](repeating: 0, count: n + 1), skipping = [Int](repeating: never, count: n + 1)
        var nextPlaced = placed, nextSkipping = skipping
        for i in 1...m {
            nextPlaced[0] = i * missing
            nextSkipping[0] = never
            steps[i * (n + 1)] = 2
            for j in 1...n {
                // A word that was misheard is next to the ones that were not, so not behind a skip.
                let equal = keys[i - 1] == heard[j - 1].key, skipped = skipping[j - 1] - (equal ? 0 : 5)
                var best = max(placed[j - 1], skipped) + (equal ? same : differ)
                var step: UInt8 = skipped > placed[j - 1] ? 5 : 1
                let without = max(placed[j], skipping[j]) + missing
                if without > best { best = without; step = skipping[j] > placed[j] ? 6 : 2 }
                nextPlaced[j] = best
                let start = nextPlaced[j - 1] + skip, more = nextSkipping[j - 1] + skipMore
                nextSkipping[j] = max(start, more)
                steps[i * (n + 1) + j] = more >= start ? step | 8 : step
            }
            swap(&placed, &nextPlaced)
            swap(&skipping, &nextSkipping)
        }
        guard var j = (1...n).max(by: { placed[$0] < placed[$1] }) else { return nil }
        var i = m, found = 0, inSkip = false
        var spoken = [Int?](repeating: nil, count: m)
        while i > 0 {
            let step = steps[i * (n + 1) + j]
            if inSkip { inSkip = step & 8 != 0; j -= 1; continue }
            if step & 3 == 1 {
                spoken[i - 1] = heard[j - 1].word
                if keys[i - 1] == heard[j - 1].key { found += 1 }
                j -= 1
            }
            i -= 1
            inSkip = step & 4 != 0
        }
        // Most of it must really be there, or this is another passage.
        guard Double(found) >= 0.7 * Double(m) else { return nil }
        guard let first = spoken.firstIndex(where: { $0 != nil }), let last = spoken.lastIndex(where: { $0 != nil }) else { return nil }
        return Match(words: Array(words[first...last]), spoken: Array(spoken[first...last]))
    }
}

/// Which parts of the recording are heard, and when each word appears.
struct ClipPlan: Equatable, Sendable {
    struct Cut: Equatable, Sendable {
        var start: Double, end: Double
        var length: Double { end - start }
    }
    struct Word: Equatable, Sendable { var text: String; var start: Double }

    /// Parts of the recording, in the order they are heard.
    var cuts: [Cut]
    /// Words with the moment they are spoken, counted from the start of the first cut.
    var words: [Word]
    var length: Double { cuts.reduce(0) { $0 + $1.length } }

    enum Problem: LocalizedError, Equatable {
        case notFound, tooLong, tooShort
        var errorDescription: String? {
            switch self {
            case .notFound: return "These words could not be found in the recording."
            case .tooLong: return "This passage is too long for a clip."
            case .tooShort: return "This passage is too short for a clip."
            }
        }
    }

    /// How loud a stretch of the recording is, every 10 ms.
    struct Loudness: Sendable {
        static let step = 0.01
        var start: Double
        var levels: [Float]
        /// Stretches without speech.
        var quiet: [Cut]

        /// The quietest moment close to a time, so that a cut falls between sounds and not inside one.
        func quietest(near time: Double, within reach: Double = 0.06) -> Double {
            let low = max(0, Int(((time - reach - start) / Self.step).rounded())), high = min(levels.count - 1, Int(((time + reach - start) / Self.step).rounded()))
            guard low <= high else { return time }
            let best = (low...high).min { levels[$0] < levels[$1] } ?? low
            // Only when it is clearly quieter there.
            let here = min(max(Int(((time - start) / Self.step).rounded()), 0), levels.count - 1)
            return levels[best] < levels[here] * 0.7 ? start + (Double(best) + 0.5) * Self.step : time
        }
    }

    /// Pauses longer than this are shortened, to the air kept after and before a word.
    static let longestPause = 0.4, airAfter = 0.15, airBefore = 0.12

    /// `quotes` are the words to be heard, in order. Everything said between them goes, and so do long
    /// pauses and sounds that are no words. `listen` gives the loudness of a part of the recording.
    static func make(_ quotes: [String], transcript: TimedTranscript, duration: Double,
                     listen: (Cut) throws -> Loudness? = { _ in nil }) throws -> ClipPlan {
        var plan = ClipPlan(cuts: [], words: [])
        let all = transcript.words
        for (number, quote) in quotes.enumerated() {
            guard let match = ClipAligner.find(quote, in: transcript),
                  let a = match.spoken.first ?? nil, let b = match.spoken.last ?? nil else { throw Problem.notFound }
            // A little air around the passage, but never the words next to it.
            let before = a > 0 ? max(0, all[a].start - all[a - 1].end) : all[a].start
            let after = b + 1 < all.count ? max(0, all[b + 1].start - all[b].end) : duration - all[b].end
            var whole = Cut(start: max(0, all[a].start - min(number == 0 ? 0.15 : 0.1, max(0.04, before / 2))),
                            end: min(duration, all[b].end + min(number == quotes.count - 1 ? 0.35 : 0.2, max(0.05, after / 2))))
            guard whole.length > 0 else { throw Problem.notFound }
            // The transcript is not exact. Where the passage begins or ends inside a sound, it goes on to the quiet beside it, never less far.
            let sound = try listen(Cut(start: max(0, whole.start - 0.15), end: min(duration, whole.end + 0.15)))
            if let sound {
                whole = Cut(start: max(0, min(whole.start, sound.quietest(near: whole.start, within: 0.1))),
                            end: min(duration, max(whole.end, sound.quietest(near: whole.end, within: 0.12))))
            }
            let cuts = remove(gaps(kept: match.spoken.compactMap { $0 }, words: all, sound: sound), from: whole)
            let offset = plan.length
            func at(_ time: Double) -> Double {
                var passed = offset
                for c in cuts {
                    if time < c.start { return passed }
                    if time <= c.end { return passed + time - c.start }
                    passed += c.length
                }
                return passed
            }
            // A word that was not heard clearly appears together with the one before it.
            var last = offset
            for (word, k) in zip(match.words, match.spoken) {
                if let k { last = max(last, at(all[k].start)) }
                plan.words.append(Word(text: word, start: last))
            }
            plan.cuts += cuts
        }
        if plan.length < 3 { throw Problem.tooShort }
        if plan.length > 100 { throw Problem.tooLong }
        return plan
    }

    /// What to take out inside a passage: words that are not in it, long pauses, and stretches where
    /// something is heard that is no word (an "um" is often missing from the transcript).
    private static func gaps(kept: [Int], words: [TimedTranscript.Word], sound: Loudness?) -> [Cut] {
        var gaps = (sound?.quiet ?? []).filter { $0.length > longestPause }
            .map { Cut(start: $0.start + airAfter, end: $0.end - airBefore) }
        for (a, b) in zip(kept, kept.dropFirst()) where b > a {
            if b > a + 1 {
                // Halfway into the space beside the dropped words, up to 80 ms.
                let from = words[a].end + min(0.08, max(0, (words[a + 1].start - words[a].end) / 2))
                let to = words[b].start - min(0.08, max(0, (words[b].start - words[b - 1].end) / 2))
                gaps.append(Cut(start: sound?.quietest(near: from) ?? from, end: sound?.quietest(near: to) ?? to))
            } else if words[b].start - words[a].end > longestPause {
                gaps.append(Cut(start: words[a].end + airAfter, end: words[b].start - airBefore))
            }
        }
        return gaps.filter { $0.length > 0.03 }.sorted { $0.start < $1.start }
    }

    /// `gaps` are sorted by their start and may overlap.
    private static func remove(_ gaps: [Cut], from whole: Cut) -> [Cut] {
        var cuts: [Cut] = [], start = whole.start
        for g in gaps where g.end > start && g.start < whole.end {
            if g.start > start { cuts.append(Cut(start: start, end: g.start)) }
            start = g.end
        }
        if start < whole.end { cuts.append(Cut(start: start, end: whole.end)) }
        // A sliver between two gaps would only be a click.
        return cuts.filter { $0.length > 0.06 }
    }

    /// When each of `count` pictures comes up. The first is there from the start, and each of the others comes with its
    /// cue, looked for after the one before. A picture whose cue is not found shares the time between its neighbours.
    static func turns(_ words: [Word], cues: [String], count: Int) -> [Double] {
        guard count > 1, let last = words.last else { return count > 0 ? [0] : [] }
        let keys = words.map { ClipAligner.key(Substring($0.text)) }
        var turns = [Double?](repeating: nil, count: count), from = 1
        turns[0] = 0
        for (k, cue) in cues.prefix(count - 1).enumerated() {
            let wanted = cue.split(whereSeparator: \.isWhitespace).map(ClipAligner.key).filter { !$0.isEmpty }
            guard !wanted.isEmpty, from + wanted.count <= keys.count,
                  let at = (from...(keys.count - wanted.count)).first(where: { Array(keys[$0..<($0 + wanted.count)]) == wanted }) else { continue }
            turns[k + 1] = max(0, words[at].start - 0.1)
            from = at + 1
        }
        for k in 1..<count where turns[k] == nil {
            let after = turns[k...].firstIndex { $0 != nil } ?? count
            let a = turns[k - 1] ?? 0, b = after < count ? turns[after] ?? a : last.start + 1
            turns[k] = a + (b - a) / Double(after - k + 1)
        }
        return turns.map { $0 ?? 0 }
    }

    /// The words of a line that is spoken from `start` to `end`, when nobody says where each one falls: long words take longer,
    /// and so does the breath after a comma or a full stop.
    static func spread(_ line: String, from start: Double, to end: Double) -> [Word] {
        let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
        let weights = words.map { w in Double(w.count + 2) + (",;:".contains(w.last!) ? 4 : ".?!".contains(w.last!) ? 7 : 0) }
        // Nothing follows the last word, so its breath does not count.
        let whole = max(1, weights.reduce(0, +) - (words.last.map { ".?!".contains($0.last!) ? 7 : 0 } ?? 0))
        var passed = 0.0
        return zip(words, weights).map { w, weight in
            defer { passed += weight }
            return Word(text: w, start: start + (end - start) * min(1, passed / whole))
        }
    }

    /// How long a picture with words on it stays when nobody speaks.
    static func reading(_ words: String) -> Double { min(8, max(3.2, 1.4 + 0.36 * Double(words.split(whereSeparator: \.isWhitespace).count))) }

    /// Words in groups that fit the screen, broken at the end of a sentence where possible.
    static func pages(_ words: [Word]) -> [[Word]] {
        var pages: [[Word]] = [], page: [Word] = [], count = 0
        for w in words {
            if !page.isEmpty, count + w.text.count > 78 { pages.append(page); page = []; count = 0 }
            page.append(w)
            count += w.text.count + 1
            let end = w.text.last { !"\"”’')".contains($0) }
            if let end, (".?!".contains(end) && count >= 22) || (",;:".contains(end) && count >= 50) {
                pages.append(page); page = []; count = 0
            }
        }
        if !page.isEmpty {
            // A word or two left over reads better with the page before it.
            if let last = pages.last, page.count <= 2, last.reduce(0, { $0 + $1.text.count + 1 }) + count <= 90 {
                pages[pages.count - 1] = last + page
            } else { pages.append(page) }
        }
        return pages
    }
}

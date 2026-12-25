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

    init(journalID: String, quotes: [String], mood: ClipMood) {
        self.journalID = journalID; self.quotes = quotes; self.mood = mood
    }

    init?(row: Any?) {
        guard let r = row as? [String: Any], let id = r["journal_id"] as? String, !id.isEmpty,
              let quotes = r["quotes"] as? [String], (1...8).contains(quotes.count),
              quotes.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              quotes.reduce(0, { $0 + $1.count }) <= 6000 else { return nil }
        self.init(journalID: id, quotes: quotes, mood: ClipMood(rawValue: r["mood"] as? String ?? "") ?? .calm)
    }

    var row: [String: Any] { ["journal_id": journalID, "quotes": quotes, "mood": mood.rawValue] }
}

/// Finds a passage among the timed words of a recording. The passage comes from the cleaned entry,
/// so fillers may be missing and some words may be spelled differently; the order is the same.
enum ClipAligner {
    /// Letters and digits only, so "Don't," and "dont" are the same word.
    static func key(_ s: Substring) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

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
                if !k.isEmpty { heard.append((k, i)) }
            }
        }
        let m = keys.count, n = heard.count
        guard (3...600).contains(m), n > 0, n <= 60_000 else { return nil }

        // Best way to lay the passage over any stretch of the transcript (Smith-Waterman style, with
        // the whole passage used). Steps: 1 = both, 2 = passage word not heard, 3 = extra word heard.
        let match = 4, differ = -2, missing = -2, extra = -1
        var steps = [UInt8](repeating: 0, count: (m + 1) * (n + 1))
        var previous = [Int](repeating: 0, count: n + 1)
        var row = previous
        for i in 1...m {
            row[0] = i * missing
            steps[i * (n + 1)] = 2
            for j in 1...n {
                var best = previous[j - 1] + (keys[i - 1] == heard[j - 1].key ? match : differ)
                var step: UInt8 = 1
                if previous[j] + missing > best { best = previous[j] + missing; step = 2 }
                if row[j - 1] + extra > best { best = row[j - 1] + extra; step = 3 }
                row[j] = best
                steps[i * (n + 1) + j] = step
            }
            swap(&previous, &row)
        }
        guard var j = (1...n).max(by: { previous[$0] < previous[$1] }) else { return nil }
        var i = m, same = 0
        var spoken = [Int?](repeating: nil, count: m)
        while i > 0 {
            switch steps[i * (n + 1) + j] {
            case 1:
                if keys[i - 1] == heard[j - 1].key { same += 1 }
                spoken[i - 1] = heard[j - 1].word
                i -= 1; j -= 1
            case 2: i -= 1
            default: j -= 1
            }
        }
        // Most of it must really be there, or this is another passage.
        guard Double(same) >= 0.7 * Double(m) else { return nil }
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

    /// `quiet` are the silent stretches of the recording; long ones inside a passage are shortened.
    static func make(_ quotes: [String], transcript: TimedTranscript, duration: Double, quiet: [Cut] = []) throws -> ClipPlan {
        var plan = ClipPlan(cuts: [], words: [])
        for quote in quotes {
            guard let match = ClipAligner.find(quote, in: transcript),
                  let a = match.spoken.first ?? nil, let b = match.spoken.last ?? nil else { throw Problem.notFound }
            let all = transcript.words
            // A little air around the passage, but never the words next to it.
            let before = a > 0 ? max(0, all[a].start - all[a - 1].end) : all[a].start
            let after = b + 1 < all.count ? max(0, all[b + 1].start - all[b].end) : duration - all[b].end
            let whole = Cut(start: max(0, all[a].start - min(0.15, max(0.04, before / 2))),
                            end: min(duration, all[b].end + min(0.35, max(0.05, after / 2))))
            guard whole.length > 0 else { throw Problem.notFound }
            let cuts = shorten(whole, quiet: quiet)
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

    /// Takes the middle out of silences longer than a natural pause.
    static func shorten(_ whole: Cut, quiet: [Cut]) -> [Cut] {
        var cuts: [Cut] = [], start = whole.start
        for q in quiet where q.length > 0.9 && q.start + 0.3 > start && q.end - 0.3 < whole.end {
            cuts.append(Cut(start: start, end: q.start + 0.3))
            start = q.end - 0.3
        }
        cuts.append(Cut(start: start, end: whole.end))
        return cuts.filter { $0.length > 0.02 }
    }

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

import Foundation

/// Where a journal is in the capture pipeline. Only `.ready` journals are
/// read for to-dos or synced.
enum JournalStatus: String, Codable {
    case transcribing   // audio saved, transcript still being produced
    case cleaning       // transcript ready, cleanup in progress
    case ready
}

/// What an entry answers: a card in Discover. The words are the source's and never the owner's, so they are kept apart from
/// the entry. A copy, so that the entry keeps its context when the find is gone. Column `about` in the cloud.
struct JournalContext: Codable, Hashable {
    var findID: String
    var title: String
    var url: String
    var source: String
    var gist: String
    var question: String

    enum CodingKeys: String, CodingKey { case findID = "find_id", title, url, source, gist, question }

    init(_ f: Find) {
        findID = f.id; title = f.title; url = f.url; source = f.source; gist = f.gist; question = f.question
    }

    init?(row: Any?) {
        guard let r = row as? [String: Any], let id = r["find_id"] as? String, let title = r["title"] as? String else { return nil }
        findID = id
        self.title = title
        url = r["url"] as? String ?? ""
        source = r["source"] as? String ?? ""
        gist = r["gist"] as? String ?? ""
        question = r["question"] as? String ?? ""
    }

    var row: [String: Any] { ["find_id": findID, "title": title, "url": url, "source": source, "gist": gist, "question": question] }
    var link: URL? { url.lowercased().hasPrefix("https://") ? URL(string: url) : nil }

    /// For a model that reads the entry: marked as someone else's words.
    var forModel: String {
        "<answers source=\"\(source)\">\nThe entry answers this piece by someone else. These are not the person's words or views.\n\(title)\n\(gist)"
            + (question.isEmpty ? "" : "\nThe question they were asked: \(question)") + "\n</answers>"
    }
}

struct Journal: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var body: String
    /// Raw speech transcript before cleanup. Kept on the phone only.
    var transcript: String?
    /// Documents-relative audio path. Audio stays on the phone and is never synced.
    var audioPath: String?
    /// Later recordings that continued this entry (also phone-only).
    var moreAudio: [String]?
    var createdAt: Date
    var updatedAt: Date
    var status: JournalStatus
    /// Read once for a title and to-dos.
    var organized: Bool
    var deleted: Bool
    /// True when this record has local changes the cloud has not seen yet.
    var dirty: Bool
    /// Set when the entry answers a card in Discover.
    var about: JournalContext? = nil

    /// Every recording of this entry, first to last.
    var audioPaths: [String] { [audioPath].compactMap { $0 } + (moreAudio ?? []) }

    /// A recording made elsewhere and added here (`AudioImport` names its files so). It keeps the date it was recorded on, however long
    /// ago, and is still new to the app: whatever only reads entries from some day on takes it as well.
    var isImported: Bool { audioPath.map { ($0 as NSString).lastPathComponent.hasPrefix(Self.importPrefix) } ?? false }
    static let importPrefix = "import_"

    /// Recorded long before today, so what it says may have moved on since.
    func isOld(now: Date = Date()) -> Bool { now.timeIntervalSince(createdAt) > 14 * 86_400 }

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        switch status {
        case .transcribing where body.isEmpty: return "New recording"
        case .cleaning where body.isEmpty: return "Cleaning up…"
        default:
            let first = body.split(separator: "\n").first.map(String.init) ?? ""
            return first.isEmpty ? "Untitled" : String(first.prefix(60))
        }
    }
}

enum ItemKind: String, Codable {
    case todo, idea, question, note
}

/// A line in the `space_items` table. Only to-dos are shown; the ideas, questions and notes that
/// earlier versions collected keep syncing, so that deleting an entry still removes them.
struct SpaceItem: Codable, Identifiable, Hashable {
    var id: String
    /// The journal space it was filed in before 0.11; empty for newer ones.
    var spaceID: String
    var journalID: String?
    var kind: ItemKind
    var text: String
    var done: Bool
    var createdAt: Date
    var updatedAt: Date
    var deleted: Bool
    var dirty: Bool
}

extension Date {
    var dayLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(self) { return "Today" }
        if cal.isDateInYesterday(self) { return "Yesterday" }
        let thisYear = cal.isDate(self, equalTo: Date(), toGranularity: .year)
        return (thisYear ? Formatters.dayThisYear : Formatters.dayOtherYear).string(from: self)
    }

    var timeLabel: String { Formatters.time.string(from: self) }
}

/// Date formatters are costly to create and lists ask for them on every row.
private enum Formatters {
    static let dayThisYear: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEEdMMM"); return f
    }()
    static let dayOtherYear: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("dMMMyyyy"); return f
    }()
    static let time: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f
    }()
}

func newID(_ prefix: String) -> String {
    prefix + "_" + UUID().uuidString.lowercased()
}

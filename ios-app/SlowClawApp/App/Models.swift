import Foundation

/// Where a journal is in the capture pipeline. Only `.ready` journals are
/// read for to-dos or synced.
enum JournalStatus: String, Codable {
    case transcribing   // audio saved, transcript still being produced
    case cleaning       // transcript ready, cleanup in progress
    case ready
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

    var displayTitle: String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        switch status {
        case .transcribing: return "New recording"
        case .cleaning: return "Cleaning up…"
        case .ready:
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

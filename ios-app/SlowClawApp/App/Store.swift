import Foundation

/// The phone's source of truth: journals and to-dos in one small
/// JSON file. Every mutation marks the record dirty so CloudSync can push it.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published private(set) var journals: [Journal] = []
    @Published private(set) var items: [SpaceItem] = []
    @Published var loadError: String?
    /// Set when store.json exists but could not be decoded. Saving stays off for the
    /// rest of the session so the unreadable file is never replaced by an empty store.
    private var readOnly = false

    var canSave: Bool { !readOnly }

    /// Called after any local change; CloudSync uses it to schedule a push.
    var onLocalChange: (@MainActor () -> Void)?

    private struct Snapshot: Codable {
        var version: Int
        var journals: [Journal]
        var items: [SpaceItem]
    }

    private var saveTask: Task<Void, Never>?

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("SlowClaw", isDirectory: true).appendingPathComponent("store.json")
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970; return d
    }()
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970; return e
    }()

    init() {
        load()
    }

    // MARK: - Persistence

    private func load() {
        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        do {
            let snap = try Self.decoder.decode(Snapshot.self, from: Data(contentsOf: url))
            journals = snap.journals
            items = snap.items
        } catch {
            // Never overwrite a file we could not read.
            let backup = url.deletingLastPathComponent()
                .appendingPathComponent("store-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: url, to: backup)
            readOnly = true
            loadError = "Saved journals could not be read. A backup copy was kept, and nothing new will be saved until the app is updated or reinstalled."
        }
    }

    /// Whether this is a file that it can load (`Backup`).
    static func reads(_ data: Data) -> Bool {
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return (try? d.decode(Snapshot.self, from: data)) != nil
    }

    /// The automatic book was removed in 0.11; its file on this phone goes too.
    static func removeOldBook() {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent().appendingPathComponent("book.json"))
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard !readOnly else { return }
        let snap = Snapshot(version: 1, journals: journals, items: items)
        do {
            let url = Self.fileURL
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try Self.encoder.encode(snap)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            loadError = "Could not save: \(error.localizedDescription)"
        }
    }

    private func changed() {
        scheduleSave()
        onLocalChange?()
    }

    // MARK: - Queries

    var visibleJournals: [Journal] {
        journals.filter { !$0.deleted }.sorted { $0.createdAt > $1.createdAt }
    }

    func journal(_ id: String) -> Journal? { journals.first { $0.id == id } }

    /// The entries that answer a card in Discover, newest first.
    func replies(to findID: String) -> [Journal] {
        journals.filter { !$0.deleted && $0.about?.findID == findID }.sorted { $0.createdAt > $1.createdAt }
    }

    var openTodos: [SpaceItem] {
        items.filter { $0.kind == .todo && !$0.done && !$0.deleted }.sorted { $0.createdAt > $1.createdAt }
    }

    /// To-dos checked off today, so a slip of the thumb can be undone.
    var todosDoneToday: [SpaceItem] {
        items.filter { $0.kind == .todo && $0.done && !$0.deleted && Calendar.current.isDateInToday($0.updatedAt) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func todos(fromJournal journalID: String) -> [SpaceItem] {
        items.filter { $0.kind == .todo && $0.journalID == journalID && !$0.deleted }
    }

    // MARK: - Journals

    @discardableResult
    func addJournal(title: String, body: String, transcript: String? = nil, audioPath: String? = nil,
                    status: JournalStatus = .ready, createdAt: Date = Date(), id: String? = nil, about: JournalContext? = nil) -> Journal {
        let now = Date()
        let j = Journal(id: id ?? newID("journal"), title: title, body: body, transcript: transcript,
                        audioPath: audioPath, moreAudio: nil, createdAt: createdAt, updatedAt: now,
                        status: status, organized: false, deleted: false, dirty: true, about: about)
        journals.append(j)
        changed()
        return j
    }

    /// Does nothing to a deleted entry: a transcript that is ready only after the delete must not bring its words back.
    func updateJournal(_ id: String, _ mutate: (inout Journal) -> Void) {
        guard let i = journals.firstIndex(where: { $0.id == id && !$0.deleted }) else { return }
        var j = journals[i]
        mutate(&j)
        guard j != journals[i] else { return }
        j.updatedAt = Date()
        j.dirty = true
        journals[i] = j
        changed()
    }

    func deleteJournal(_ id: String) {
        updateJournal(id) { $0.deleted = true; $0.body = ""; $0.title = ""; $0.transcript = nil; $0.about = nil }
        // Items that came from this journal go too.
        for item in items where item.journalID == id && !item.deleted {
            updateItem(item.id) { $0.deleted = true }
        }
        if let j = journal(id) { removeAudio(of: j) }
        AtlasStore.shared.journalDeleted(id)
        VoiceClipStore.shared.journalDeleted(id)
    }

    /// All recordings of an entry, and the files that hold their words with the time of each.
    private func removeAudio(of j: Journal) {
        let used = Set(journals.lazy.filter { !$0.deleted }.flatMap(\.audioPaths))
        for path in j.audioPaths where !used.contains(path) {
            guard let url = AudioRecorder.absoluteURL(forMediaRelativePath: path) else { continue }
            try? FileManager.default.removeItem(at: url)
            TimedTranscriptStore.remove(for: url)
        }
    }

    /// Up to 1.0.13 a deleted entry left its continued recordings and the files with its words behind.
    func removeLeftoverAudio() {
        for j in journals where j.deleted && !j.audioPaths.isEmpty { removeAudio(of: j) }
    }

    /// Bulk insert used by the one-time legacy import. Skips IDs already present.
    func importLegacy(_ incoming: [Journal]) -> Int {
        let existing = Set(journals.map(\.id))
        let fresh = incoming.filter { !existing.contains($0.id) }
        guard !fresh.isEmpty else { return 0 }
        journals.append(contentsOf: fresh)
        changed()
        return fresh.count
    }

    // MARK: - To-dos

    @discardableResult
    func addTodo(_ text: String, journalID: String? = nil) -> SpaceItem? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        // Reading an entry twice adds nothing: neither a to-do still open, nor one from that same
        // entry that was already checked off or removed.
        if items.contains(where: { $0.kind == .todo && $0.text.caseInsensitiveCompare(clean) == .orderedSame
            && ((!$0.done && !$0.deleted) || (journalID != nil && $0.journalID == journalID)) }) { return nil }
        let now = Date()
        let item = SpaceItem(id: newID("item"), spaceID: "", journalID: journalID, kind: .todo,
                             text: String(clean.prefix(500)), done: false, createdAt: now, updatedAt: now,
                             deleted: false, dirty: true)
        items.append(item)
        changed()
        return item
    }

    func updateItem(_ id: String, _ mutate: (inout SpaceItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[i]
        mutate(&item)
        guard item != items[i] else { return }
        item.updatedAt = Date()
        item.dirty = true
        items[i] = item
        changed()
    }

    // MARK: - Sync support

    var dirtyJournals: [Journal] { journals.filter { $0.dirty && $0.status == .ready } }
    var dirtyItems: [SpaceItem] { items.filter(\.dirty) }

    /// Clears dirty flags only for records that did not change while the push was in flight.
    func markPushed(journals pushedJ: [Journal], items pushedI: [SpaceItem]) {
        for p in pushedJ { if let i = journals.firstIndex(where: { $0.id == p.id }), journals[i].updatedAt == p.updatedAt { journals[i].dirty = false } }
        for p in pushedI { if let i = items.firstIndex(where: { $0.id == p.id }), items[i].updatedAt == p.updatedAt { items[i].dirty = false } }
        scheduleSave()
    }

    /// Marks everything dirty, e.g. after signing in to a new account.
    func markAllDirty() {
        for i in journals.indices { journals[i].dirty = true }
        for i in items.indices { items[i].dirty = true }
        scheduleSave()
    }

    /// Applies a record from the cloud when it is newer than the local copy.
    func applyRemote(journal r: Journal) {
        if let i = journals.firstIndex(where: { $0.id == r.id }) {
            let local = journals[i]
            guard r.updatedAt > local.updatedAt else { return }
            var merged = local
            merged.title = r.title; merged.body = r.body; merged.about = r.about
            merged.deleted = r.deleted; merged.updatedAt = r.updatedAt; merged.dirty = false
            if r.deleted { merged.transcript = nil }
            journals[i] = merged
            if r.deleted {
                removeAudio(of: merged)
                VoiceClipStore.shared.journalDeleted(r.id)
            }
        } else {
            journals.append(r)
        }
        scheduleSave()
    }

    func applyRemote(item r: SpaceItem) {
        if let i = items.firstIndex(where: { $0.id == r.id }) {
            guard r.updatedAt > items[i].updatedAt else { return }
            items[i] = r
        } else {
            items.append(r)
        }
        scheduleSave()
    }
}

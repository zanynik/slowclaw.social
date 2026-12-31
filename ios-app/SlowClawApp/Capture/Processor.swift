import Foundation
import Speech
import UIKit

/// Runs the capture pipeline: transcribe → clean up → title and to-dos.
/// Everything happens on the phone; journals are saved first so nothing is lost.
@MainActor
final class Processor: ObservableObject {
    static let shared = Processor()

    @Published private(set) var activity: String?

    private let store = Store.shared
    private var running = false
    /// Recordings whose careful transcript failed once. The second time, the words heard while recording stay.
    private var triedAgain: Set<String> = []
    /// Those of them that failed while the app was closed. They go on when it is open again.
    private var waitingForApp: Set<String> = []
    /// Recent entries still to be read again for to-dos, see `catchUpKey`.
    private var catchUp: [String] = []

    /// Journals created after this date are read for a title and to-dos automatically. Older ones,
    /// such as those restored from the cloud on a new phone, are left as they are. Imported recordings are always read.
    private var autoOrganizeSince: Date {
        let key = "slowclaw.auto-organize-since"
        if let v = UserDefaults.standard.object(forKey: key) as? Double { return Date(timeIntervalSince1970: v) }
        let now = Date()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: key)
        return now
    }

    /// Before 0.11, to-dos were lost whenever an entry could not be filed into a space, which is
    /// what happened when Apple Intelligence gave no answer. The last two weeks are read again
    /// once, as soon as it is available.
    private static let catchUpKey = "slowclaw.todos.caught-up"

    private func startCatchUp() {
        guard catchUp.isEmpty, OnDeviceAI.isAvailable, !UserDefaults.standard.bool(forKey: Self.catchUpKey) else { return }
        catchUp = store.visibleJournals.filter {
            $0.status == .ready && $0.organized && Self.isRecent($0) && store.todos(fromJournal: $0.id).isEmpty
        }.map(\.id)
        if catchUp.isEmpty { UserDefaults.standard.set(true, forKey: Self.catchUpKey) }
    }

    /// Old entries give no to-dos: they would be out of date.
    private static func isRecent(_ j: Journal) -> Bool { Date().timeIntervalSince(j.createdAt) < 14 * 86_400 }

    func start() {
        _ = autoOrganizeSince
        startCatchUp()
        kick()
    }

    // MARK: - Capture entry points

    /// Called when a recording stops. Saves the words heard while recording immediately, then writes the
    /// recording out again in the careful mode, which replaces them before anything else reads the entry.
    func saveRecording(title: String, transcript: String, audioURL: URL?, about: JournalContext? = nil) {
        let raw = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = audioURL.flatMap { AudioRecorder.documentsRelativePath(for: $0) }
        guard !raw.isEmpty || path != nil else { return }
        store.addJournal(title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                         body: raw, transcript: raw.isEmpty ? nil : raw, audioPath: path,
                         status: path == nil ? .cleaning : .transcribing, about: about)
        store.saveNow()
        kick()
    }

    /// An audio file from elsewhere (Voice Memos, Files): saved as an entry dated when it was
    /// recorded, then transcribed like any recording.
    func importRecording(title: String, audioURL: URL, recordedAt: Date) {
        guard let path = AudioRecorder.documentsRelativePath(for: audioURL) else { return }
        store.addJournal(title: title, body: "", audioPath: path, status: .transcribing, createdAt: recordedAt)
        store.saveNow()
    }

    /// Adds a new recording to an existing entry, so one topic stays in one place.
    /// The audio is kept with the entry; the words are transcribed, cleaned and appended.
    func appendRecording(to id: String, transcript: String, audioURL: URL?) {
        // Deleted meanwhile, for example on the website: the words still get an entry.
        guard let entry = store.journal(id), !entry.deleted else {
            return saveRecording(title: "", transcript: transcript, audioURL: audioURL)
        }
        let path = audioURL.flatMap { AudioRecorder.documentsRelativePath(for: $0) }
        if let path { store.updateJournal(id) { $0.moreAudio = ($0.moreAudio ?? []) + [path] } }
        let live = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = "\n\n— Continued \(Date().formatted(date: .abbreviated, time: .shortened)) —\n\n"
        // What was heard while recording is there at once, so that closing the app loses nothing.
        let quick = live.isEmpty ? "" : marker + BasicCleanup.clean(live)
        if !live.isEmpty {
            store.updateJournal(id) {
                $0.body += quick
                $0.transcript = ($0.transcript ?? "") + "\n\n" + live
            }
        }
        store.saveNow()
        Task {
            await OpenWriter.shared.holdingTheApp { [self] in
                var raw = live
                if let audioURL {
                    activity = "Transcribing…"
                    if let careful = await writeOut(audioURL, heard: live) { raw = careful }
                }
                guard !raw.isEmpty else { return }
                activity = "Cleaning up transcript…"
                let cleaned = await OnDeviceAI.cleanTranscript(raw)
                store.updateJournal(id) {
                    $0.body = Self.replacingLast(quick, in: $0.body, with: marker + cleaned)
                    $0.transcript = Self.replacingLast(live.isEmpty ? "" : "\n\n" + live, in: $0.transcript ?? "", with: "\n\n" + raw)
                }
                // New words may hold new to-dos.
                await organize(id)
            }
            activity = nil
            kick()
        }
    }

    func saveText(title: String, body: String) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !title.isEmpty else { return }
        store.addJournal(title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: text)
        kick()
    }

    // MARK: - Pipeline

    // Both are shorter than what the open model reads, so it never takes them for an entry.
    static let nothingHeard = "(No speech was recognized. The audio is saved on this phone.)"
    static let speechOff = "(Not written out: speech recognition is off in iPhone Settings.)"

    /// Entries recorded while speech recognition was off are written out once it is on.
    private func retryUnwritten() {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        for j in store.visibleJournals where j.body == Self.speechOff && j.audioPath != nil {
            store.updateJournal(j.id) { $0.body = ""; $0.status = .transcribing; $0.organized = false }
        }
    }

    func kick() {
        if UIApplication.shared.applicationState != .background { waitingForApp.removeAll() }
        guard !running else { return }
        retryUnwritten()
        running = true
        Task {
            // Recordings are mostly put away right after Stop.
            await OpenWriter.shared.holdingTheApp { await self.drain() }
            running = false
        }
    }

    private func drain() async {
        while true {
            if let j = store.visibleJournals.last(where: { $0.status == .transcribing && !waitingForApp.contains($0.id) }) {
                await transcribe(j)
            } else if let j = store.visibleJournals.last(where: { $0.status == .cleaning }) {
                await clean(j)
            } else if let j = store.visibleJournals.last(where: { $0.status == .ready && !$0.organized && ($0.createdAt >= autoOrganizeSince || $0.isImported) }) {
                await organize(j.id)
            } else if let id = catchUp.first {
                await organize(id)
                catchUp.removeFirst()
                if catchUp.isEmpty { UserDefaults.standard.set(true, forKey: Self.catchUpKey) }
            } else if let j = store.visibleJournals.last(where: { AtlasStore.shared.needsMapping($0) }) {
                activity = "Linking to your ideas…"
                await AtlasStore.shared.map(j)
            } else {
                break
            }
        }
        activity = nil
        OpenWriter.shared.kick()
    }

    private func transcribe(_ j: Journal) async {
        activity = "Transcribing…"
        guard let path = j.audioPath, let url = AudioRecorder.absoluteURL(forMediaRelativePath: path),
              FileManager.default.fileExists(atPath: url.path) else {
            store.updateJournal(j.id) { $0.status = .ready; if $0.body.isEmpty { $0.body = "(Audio could not be found.)" } }
            return
        }
        let heard = (j.transcript ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let careful = await writeOut(url, heard: heard)
        if careful == nil, !heard.isEmpty, triedAgain.insert(j.id).inserted {
            // iOS stops this work when the app is closed for long.
            if UIApplication.shared.applicationState == .background { waitingForApp.insert(j.id) }
            return
        }
        let raw = careful ?? heard
        if raw.isEmpty {
            store.updateJournal(j.id) {
                $0.status = .ready
                $0.body = SFSpeechRecognizer.authorizationStatus() == .authorized ? Self.nothingHeard : Self.speechOff
                $0.organized = true
            }
        } else {
            store.updateJournal(j.id) { $0.transcript = raw; $0.body = raw; $0.status = .cleaning }
        }
    }

    /// The words of a recording from the careful mode, which hears more than the fast one that runs while recording.
    /// `heard` is what the fast one gave. Nil when nothing came out, or too little to take the place of `heard`.
    private func writeOut(_ url: URL, heard: String) async -> String? {
        let raw = await Task.detached(priority: .userInitiated) {
            // The older recognizer is no better than what is already there.
            await Transcriber.transcribe(url: url, olderToo: heard.isEmpty)
        }.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.canReplace(heard, with: raw) else { return nil }
        // Long gaps go only now: words that the fast mode missed must not be cut out as silence.
        if !heard.isEmpty, let timing = TimedTranscriptStore.load(for: url), Self.sameWords(timing.text, raw) {
            _ = try? await RecordingSilence.trim(url, timing: timing)
        }
        return raw
    }

    /// Less than half of the words means that something went wrong, not that the fast mode heard too much.
    nonisolated static func canReplace(_ heard: String, with careful: String) -> Bool {
        let new = careful.split(whereSeparator: \.isWhitespace).count
        return new > 0 && new * 2 >= heard.split(whereSeparator: \.isWhitespace).count
    }

    nonisolated static func sameWords(_ a: String, _ b: String) -> Bool {
        a.filter { !$0.isWhitespace } == b.filter { !$0.isWhitespace }
    }

    /// Puts `new` where `old` stands last. An empty `old` was never added, so `new` goes to the end. Text the person changed meanwhile stays.
    nonisolated static func replacingLast(_ old: String, in text: String, with new: String) -> String {
        if old.isEmpty { return text + new }
        guard let range = text.range(of: old, options: .backwards) else { return text }
        return text.replacingCharacters(in: range, with: new)
    }

    private func clean(_ j: Journal) async {
        activity = "Cleaning up transcript…"
        let source = j.transcript ?? j.body
        let cleaned = await OnDeviceAI.cleanTranscript(source)
        store.updateJournal(j.id) {
            // Respect edits the user made while cleanup was running.
            if $0.body == source || $0.body.isEmpty { $0.body = cleaned }
            $0.status = .ready
        }
    }

    /// Gives the entry a title if it has none, and adds the to-dos it mentions. Safe to call repeatedly.
    func organize(_ id: String) async {
        guard let j = store.journal(id), j.status == .ready, !j.deleted else { return }
        activity = "Looking for to-dos…"
        let result = await OnDeviceAI.organize(title: j.title, body: j.body)
        store.updateJournal(id) {
            $0.organized = true
            if $0.title.trimmingCharacters(in: .whitespaces).isEmpty, !result.title.isEmpty {
                $0.title = String(result.title.prefix(80))
            }
        }
        guard Self.isRecent(j) else { return }
        // Without Apple Intelligence these come from simple rules, so the open model reads the entry for them when it is on.
        if OpenWriter.shared.findsTodos { return }
        for text in result.todos { store.addTodo(text, journalID: id) }
    }

    func reclean(_ id: String) async {
        guard let j = store.journal(id) else { return }
        let source = j.transcript ?? j.body
        activity = "Cleaning up transcript…"
        let cleaned = await OnDeviceAI.cleanTranscript(source)
        store.updateJournal(id) { $0.body = cleaned }
        activity = nil
    }

    // MARK: - Re-transcribe

    /// Transcribes one saved recording again from its audio file and cleans it up.
    /// Changes nothing: the caller shows the result and applies it with `applyRetranscription`.
    func retranscribe(url: URL) async -> (raw: String, cleaned: String)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let raw = await Task.detached(priority: .userInitiated) { await Transcriber.transcribe(url: url) }.value
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let cleaned = await OnDeviceAI.cleanTranscript(raw)
        return (raw, cleaned)
    }

    /// Puts a fresh transcript of recording `part` (of `parts`) into the entry. With one
    /// recording the whole text is replaced; with several, only that recording's section.
    /// Returns false when the sections can no longer be told apart (the text was edited).
    @discardableResult
    func applyRetranscription(journalID: String, part: Int, parts: Int, raw: String, cleaned: String) -> Bool {
        guard let j = store.journal(journalID) else { return false }
        let body: String
        if parts <= 1 {
            body = cleaned
        } else if let replaced = Self.replacingPart(part, of: j.body, parts: parts, with: cleaned) {
            body = replaced
        } else {
            return false
        }
        store.updateJournal(journalID) {
            $0.body = body
            if parts <= 1 { $0.transcript = raw }
            $0.status = .ready
        }
        kick()
        return true
    }

    /// Adds a fresh transcript to the end of the entry, for when sections cannot be matched.
    func appendRetranscription(journalID: String, part: Int, cleaned: String) {
        store.updateJournal(journalID) { $0.body += "\n\n— Recording \(part + 1), transcribed again —\n\n" + cleaned }
        kick()
    }

    /// The marker `appendRecording` puts between recordings.
    nonisolated static let continuedMarker = #"\n\n— Continued [^\n]*—\n\n"#

    /// Replaces section `index` of a body made of `parts` recordings joined by the
    /// continuation marker. Nil when the body does not have exactly that many sections.
    nonisolated static func replacingPart(_ index: Int, of body: String, parts: Int, with text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: continuedMarker) else { return nil }
        let ns = body as NSString
        let markers = regex.matches(in: body, range: NSRange(location: 0, length: ns.length)).map(\.range)
        guard markers.count == parts - 1, (0..<parts).contains(index) else { return nil }
        var sections: [String] = []
        var start = 0
        for m in markers {
            sections.append(ns.substring(with: NSRange(location: start, length: m.location - start)))
            start = m.location + m.length
        }
        sections.append(ns.substring(from: start))
        sections[index] = text
        var out = sections[0]
        for (k, m) in markers.enumerated() { out += ns.substring(with: m) + sections[k + 1] }
        return out
    }
}

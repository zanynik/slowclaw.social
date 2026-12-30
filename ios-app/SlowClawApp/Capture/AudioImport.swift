import Foundation
import UniformTypeIdentifiers

/// Brings audio recorded elsewhere (Voice Memos, Files) into the journal. Each file is copied
/// into the app's own Recordings folder, so it stays on the phone like any recording, and is then
/// transcribed and cleaned up on the phone like one.
@MainActor
enum AudioImport {
    /// The audio types offered in the file picker and declared in Info.plist.
    static let types: [UTType] = [.audio, .mpeg4Audio, .mp3, .wav, .aiff]

    /// Imports each file once; returns how many became new entries.
    @discardableResult
    static func importFiles(_ urls: [URL]) -> Int {
        let added = save(urls)
        if added > 0 { Processor.shared.kick() }
        return added
    }

    /// Imports whatever sharing left in the app's Inbox. iOS puts every shared file there, so this
    /// also picks up files whose open request never arrived or was cut short.
    @discardableResult
    static func importInbox() -> Int {
        // While the store can't be saved, leave the files where they are.
        guard Store.shared.canSave else { return 0 }
        return importFiles(waitingFiles(in: inboxFolder))
    }

    /// Saves each file as an entry without starting transcription.
    static func save(_ urls: [URL]) -> Int {
        urls.filter { importFile($0) }.count
    }

    static func waitingFiles(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true }
    }

    private static func importFile(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        // The same file shared twice becomes one entry.
        guard !isInJournal(url) else { cleanUpInbox(url); return false }
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let recorded = values?.creationDate ?? values?.contentModificationDate ?? Date()

        let dir = AudioRecorder.recordingsDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let dest = dir.appendingPathComponent("\(Journal.importPrefix)\(UUID().uuidString).\(ext)")
        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            return false
        }
        let name = url.deletingPathExtension().lastPathComponent
        Processor.shared.importRecording(title: title(for: name), audioURL: dest, recordedAt: recorded)
        cleanUpInbox(url)
        return true
    }

    /// Whether an entry already holds this exact audio. Only files of the same size are read.
    private static func isInJournal(_ url: URL) -> Bool {
        let fm = FileManager.default
        func size(_ path: String) -> Int? { (try? fm.attributesOfItem(atPath: path))?[.size] as? Int }
        guard let wanted = size(url.path) else { return false }
        return Store.shared.visibleJournals.contains { j in
            ([j.audioPath].compactMap { $0 } + (j.moreAudio ?? [])).contains { rel in
                guard let saved = AudioRecorder.absoluteURL(forMediaRelativePath: rel),
                      size(saved.path) == wanted else { return false }
                return fm.contentsEqual(atPath: saved.path, andPath: url.path)
            }
        }
    }

    /// Voice Memos names files like "New Recording 12"; keep a real name, drop a bare default.
    nonisolated static func title(for fileName: String) -> String {
        let t = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.range(of: #"^(New Recording|Recording)( \d+)?$"#, options: .regularExpression) != nil { return "" }
        return t
    }

    /// Files handed over by "Open in" land in Documents/Inbox; the copy is ours now.
    private static func cleanUpInbox(_ url: URL) {
        if url.deletingLastPathComponent().lastPathComponent == "Inbox" {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static var inboxFolder: URL {
        AudioRecorder.recordingsDirectory().deletingLastPathComponent()
            .appendingPathComponent("Inbox", isDirectory: true)
    }
}

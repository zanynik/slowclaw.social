import Foundation
import UniformTypeIdentifiers

/// Brings audio recorded elsewhere (Voice Memos, Files) into the journal. Each file is copied
/// into the app's own Recordings folder, so it stays on the phone like any recording, and is then
/// transcribed and cleaned up on the phone like one.
@MainActor
enum AudioImport {
    /// The audio types offered in the file picker.
    static let types: [UTType] = [.audio, .mpeg4Audio, .mp3, .wav, .aiff]

    /// Imports each file once; returns how many became new entries.
    @discardableResult
    static func importFiles(_ urls: [URL]) -> Int {
        let added = urls.filter { importFile($0) }.count
        if added > 0 { Processor.shared.kick() }
        return added
    }

    /// Imports everything "Share → SlowClaw" left for the app (the SlowClawShare extension).
    static func importShared() {
        // While the store can't be saved, leave the files where they are.
        guard Store.shared.canSave, let folder = SharedInbox.folder else { return }
        if saveShared(in: folder) > 0 { Processor.shared.kick() }
    }

    /// Makes entries of the waiting files and clears them away once each is in the journal.
    static func saveShared(in folder: URL) -> Int {
        var added = 0
        for file in SharedInbox.waiting(in: folder) {
            if importFile(file) { added += 1 } else if !isInJournal(file) { continue }
            SharedInbox.remove(file)
        }
        return added
    }

    private static func importFile(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        // The same file shared twice becomes one entry.
        guard !isInJournal(url) else { return false }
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
}

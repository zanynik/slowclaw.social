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
        // While the store can't be saved, leave the recordings where they are.
        guard Store.shared.canSave, !importingShared else { return }
        importingShared = true
        Task {
            let added = await saveShared()
            importingShared = false
            if added > 0 { Processor.shared.kick() }
        }
    }
    private static var importingShared = false

    /// Makes entries of the waiting recordings and clears each away once it is in the journal.
    static func saveShared() async -> Int {
        var added = 0
        for recording in await Task.detached(operation: { SharedInbox.waiting() }).value {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(recording.id, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            // The file gets its own name and date back, which importFile reads. Long recordings take
            // a moment, so this happens off the main thread.
            let file = folder.appendingPathComponent((recording.name as NSString).lastPathComponent)
            let ready = await Task.detached {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try SharedInbox.write(recording, to: file)
                    try FileManager.default.setAttributes([.creationDate: recording.recordedAt], ofItemAtPath: file.path)
                    return true
                } catch { return false }
            }.value
            guard ready else { continue }
            if importFile(file) { added += 1 } else if !isInJournal(file) { continue }
            SharedInbox.remove(recording.id)
        }
        await Task.detached { SharedInbox.removeUnfinished() }.value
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
            j.audioPaths.contains { rel in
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

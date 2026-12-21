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
        var added = 0
        for url in urls where importFile(url) { added += 1 }
        if added > 0 { Processor.shared.kick() }
        return added
    }

    private static func importFile(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
        let recorded = values?.creationDate ?? values?.contentModificationDate ?? Date()
        let size = values?.fileSize ?? 0
        let name = url.deletingPathExtension().lastPathComponent
        // The same file shared twice becomes one entry.
        let fingerprint = "\(name)|\(size)|\(Int(recorded.timeIntervalSince1970))"
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        guard !seen.contains(fingerprint) else { cleanUpInbox(url); return false }

        let dir = AudioRecorder.recordingsDirectory()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let dest = dir.appendingPathComponent("import_\(UUID().uuidString).\(ext)")
        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            return false
        }
        cleanUpInbox(url)
        Processor.shared.importRecording(title: title(for: name), audioURL: dest, recordedAt: recorded)
        seen.insert(fingerprint)
        UserDefaults.standard.set(Array(seen).suffix(2000), forKey: seenKey)
        return true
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

    private static let seenKey = "slowclaw.audio-import.seen"
}

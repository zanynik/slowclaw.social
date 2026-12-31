import AppleArchive
import SwiftUI
import System
import UniformTypeIdentifiers

/// One file with everything the app keeps on this iPhone, for a new or a lost one. It is an ordinary Apple Archive (a Mac opens it with a
/// double click) and is not encrypted. The key that signs in is left out: whoever has it can sign in as the owner.
///
/// A backup is added to what is on the iPhone and never replaces it. That happens at the next start, before any store has read its file.
enum Backup {
    struct Problem: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Manifest: Codable, Equatable {
        var format = 1
        var made: Date
        var version: String
        var entries: Int
        var recordings: Int
    }

    static let files = ["store.json", "works.json", "atlas.json", "discover.json", "news.json", "open-stories.json"]
    private static let settings = "settings.plist", manifest = "backup.json", audio = "Recordings"
    /// Painted pictures and spoken lines (`MadeFiles`), inside the data folder as well as in the backup.
    private static let painted = "made"

    static var dataFolder: URL {
        (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("SlowClaw", isDirectory: true)
    }
    /// An unpacked backup that waits for the next start.
    private static var waiting: URL { dataFolder.deletingLastPathComponent().appendingPathComponent("SlowClaw-restore", isDirectory: true) }

    /// What the app remembers about its own work. Not whether the Feed is on: that is agreed to on each iPhone. No sign-in, no lock.
    static func keeps(_ key: String) -> Bool {
        if ["slowclaw.commons.name", "slowclaw.commons.author", "slowclaw.auto-organize-since", "slowclaw.todos.caught-up"].contains(key) { return true }
        return key.hasPrefix("slowclaw.open.") && !["slowclaw.open.enabled", "slowclaw.open.private", OpenModel.makersKey].contains(key)
    }

    // MARK: - Making one

    static func audioSize(in folder: URL) -> Int {
        regularFiles(in: folder).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }

    /// Writes the backup and returns the file. `entries` only tells the owner later which backup it is.
    static func make(data: URL, recordings: URL?, settings values: [String: Any], entries: Int, version: String, into folder: URL) throws -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("backup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage.appendingPathComponent(audio), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        for name in files where fm.fileExists(atPath: data.appendingPathComponent(name).path) {
            try fm.copyItem(at: data.appendingPathComponent(name), to: stage.appendingPathComponent(name))
        }
        var count = 0
        for url in recordings.map(regularFiles(in:)) ?? [] {
            let to = stage.appendingPathComponent(audio).appendingPathComponent(url.lastPathComponent)
            // A link costs no space. A copy where links are not possible.
            do { try fm.linkItem(at: url, to: to) } catch { try fm.copyItem(at: url, to: to) }
            if url.pathExtension != "json" { count += 1 }
        }
        try fm.createDirectory(at: stage.appendingPathComponent(painted), withIntermediateDirectories: true)
        for url in regularFiles(in: data.appendingPathComponent(painted)) {
            let to = stage.appendingPathComponent(painted).appendingPathComponent(url.lastPathComponent)
            do { try fm.linkItem(at: url, to: to) } catch { try fm.copyItem(at: url, to: to) }
        }
        try PropertyListSerialization.data(fromPropertyList: values.filter { keeps($0.key) }, format: .binary, options: 0)
            .write(to: stage.appendingPathComponent(settings))
        try JSONEncoder().encode(Manifest(made: Date(), version: version, entries: entries, recordings: count))
            .write(to: stage.appendingPathComponent(manifest))

        let out = folder.appendingPathComponent("SlowClaw \(Date().formatted(.iso8601.year().month().day())).aar")
        try? fm.removeItem(at: out)
        do { try pack(stage, to: out) } catch {
            try? fm.removeItem(at: out)
            throw Problem(message: "The backup could not be written. Is there enough free space on this iPhone?")
        }
        return out
    }

    private static func pack(_ folder: URL, to file: URL) throws {
        guard let bytes = ArchiveByteStream.fileStream(path: FilePath(file.path), mode: .writeOnly, options: [.create, .truncate], permissions: FilePermissions(rawValue: 0o600)),
              let small = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: bytes),
              let entries = ArchiveStream.encodeStream(writingTo: small),
              let keys = ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MTM") else { throw Problem(message: "The backup could not be written.") }
        var failed: Error?
        do { try entries.writeDirectoryContents(archiveFrom: FilePath(folder.path), keySet: keys) } catch { failed = error }
        // Closing writes what is left, so a full disk can also show here.
        for close in [entries.close, small.close, bytes.close] { do { try close() } catch { failed = failed ?? error } }
        if let failed { throw failed }
    }

    // MARK: - Reading one

    /// Unpacks a backup and says what is in it. Nothing changes yet: `accept` or `discard` comes next.
    static func open(_ file: URL) throws -> (folder: URL, manifest: Manifest) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("restore-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try unpack(file, to: folder)
            guard let data = read(manifest, in: folder), let m = try? JSONDecoder().decode(Manifest.self, from: data) else {
                throw Problem(message: "This is not a SlowClaw backup.")
            }
            guard m.format == 1 else { throw Problem(message: "This backup was made by a newer SlowClaw. Update the app first.") }
            return (folder, m)
        } catch {
            try? fm.removeItem(at: folder)
            throw error is Problem ? error : Problem(message: "This file could not be read as a SlowClaw backup.")
        }
    }

    private static func unpack(_ file: URL, to folder: URL) throws {
        guard let bytes = ArchiveByteStream.fileStream(path: FilePath(file.path), mode: .readOnly, options: [], permissions: FilePermissions(rawValue: 0o600)) else {
            throw Problem(message: "The file could not be opened.")
        }
        defer { try? bytes.close() }
        guard let small = ArchiveByteStream.decompressionStream(readingFrom: bytes) else { throw Problem(message: "This is not a SlowClaw backup.") }
        defer { try? small.close() }
        guard let entries = ArchiveStream.decodeStream(readingFrom: small) else { throw Problem(message: "This is not a SlowClaw backup.") }
        defer { try? entries.close() }
        guard let out = ArchiveStream.extractStream(extractingTo: FilePath(folder.path), flags: [.ignoreOperationNotPermitted]) else {
            throw Problem(message: "The backup could not be unpacked.")
        }
        defer { try? out.close() }
        _ = try ArchiveStream.process(readingFrom: entries, writingTo: out)
    }

    static func accept(_ folder: URL) throws {
        try? FileManager.default.removeItem(at: waiting)
        try FileManager.default.createDirectory(at: waiting.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: waiting)
    }

    static func discard(_ folder: URL) { try? FileManager.default.removeItem(at: folder) }

    /// First thing at the start of the app.
    @MainActor static func finishRestore() {
        guard FileManager.default.fileExists(atPath: waiting.path) else { return }
        add(waiting, data: dataFolder, recordings: AudioRecorder.recordingsDirectory(), defaults: .standard)
        discard(waiting)
    }

    /// Adds an unpacked backup to what is there. Doing it twice changes nothing, so a crash halfway does no harm.
    @MainActor static func add(_ folder: URL, data: URL, recordings: URL, defaults: UserDefaults) {
        let fm = FileManager.default
        try? fm.createDirectory(at: data, withIntermediateDirectories: true)
        try? fm.createDirectory(at: recordings, withIntermediateDirectories: true)
        let made = data.appendingPathComponent(painted, isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        // The recordings and pictures first, so that nothing points to a file that is not there yet.
        for (from, target) in [(audio, recordings), (painted, made)] {
            for url in regularFiles(in: folder.appendingPathComponent(from)) {
                let to = target.appendingPathComponent(url.lastPathComponent)
                if !fm.fileExists(atPath: to.path) { try? fm.moveItem(at: url, to: to) }
            }
        }
        for name in files {
            guard let theirs = read(name, in: folder), let backup = try? JSONSerialization.jsonObject(with: theirs) else { continue }
            let url = data.appendingPathComponent(name)
            let mine = try? Data(contentsOf: url)
            let here = mine.flatMap { try? JSONSerialization.jsonObject(with: $0) }
            // A file that cannot be read any more is put aside, and the backup takes its place.
            if mine != nil, here == nil { try? fm.moveItem(at: url, to: data.appendingPathComponent("unreadable-\(Int(Date().timeIntervalSince1970))-\(name)")) }
            guard let all = try? JSONSerialization.data(withJSONObject: merged(here, backup)), isReadable(name, all) else { continue }
            try? all.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if let data = read(settings, in: folder), let values = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            for (key, value) in values where keeps(key) {
                if let here = defaults.dictionary(forKey: key), let there = value as? [String: Any] {
                    defaults.set(there.merging(here) { _, mine in mine }, forKey: key)
                } else if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
            }
        }
    }

    /// The store that owns the file must be able to read the result, or it would start empty.
    @MainActor private static func isReadable(_ name: String, _ data: Data) -> Bool {
        switch name {
        case "store.json": return Store.reads(data)
        case "works.json": return WorksStore.reads(data)
        case "atlas.json": return AtlasStore.reads(data)
        case "discover.json": return DiscoverStore.reads(data)
        default: return true
        }
    }

    /// Lists are joined by `id`, and of two versions the one changed last stays: so what was deleted after the backup stays deleted.
    /// Everything else stays as it is on the iPhone, if it is there.
    static func merged(_ here: Any?, _ backup: Any) -> Any {
        guard let here else { return backup }
        if let a = here as? [Any], let b = backup as? [Any] { return joined(a, b) }
        guard let a = here as? [String: Any], let b = backup as? [String: Any] else { return here }
        return a.merging(b) { x, y in
            if let p = x as? [Any], let q = y as? [Any] { return joined(p, q) }
            if let p = x as? [String: Any], let q = y as? [String: Any] { return p.merging(q) { mine, _ in mine } }
            return x
        }
    }

    private static func joined(_ here: [Any], _ backup: [Any]) -> [Any] {
        if here.isEmpty { return backup }
        guard var all = here as? [[String: Any]], let more = backup as? [[String: Any]] else { return here }
        var places: [String: Int] = [:]
        for (i, row) in all.enumerated() {
            guard let id = row["id"] as? String else { return here }
            places[id] = i
        }
        func changed(_ row: [String: Any]) -> Double { (row["updatedAt"] as? NSNumber)?.doubleValue ?? 0 }
        for row in more {
            guard let id = row["id"] as? String else { continue }
            if let i = places[id] {
                if changed(row) > changed(all[i]) { all[i] = row }
            } else {
                places[id] = all.count
                all.append(row)
            }
        }
        return all
    }

    // MARK: - Files

    /// Only ordinary files, never links: a backup comes from outside.
    private static func regularFiles(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])) ?? []).filter(isRegular)
    }

    private static func isRegular(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }

    private static func read(_ name: String, in folder: URL) -> Data? {
        let url = folder.appendingPathComponent(name)
        return isRegular(url) ? try? Data(contentsOf: url) : nil
    }
}

/// In Settings: make a backup, or bring one back.
struct BackupSection: View {
    @EnvironmentObject private var store: Store
    @State private var withAudio = true
    @State private var audioSize = 0
    @State private var working: String?
    @State private var made: URL?
    @State private var saving = false
    @State private var picking = false
    @State private var opened: (folder: URL, manifest: Backup.Manifest)?
    @State private var message: String?

    var body: some View {
        Section {
            Button(action: make) { Label("Back up everything", systemImage: "externaldrive") }
            if audioSize > 0 {
                Toggle("With recordings (\(audioSize.formatted(.byteCount(style: .file))))", isOn: $withAudio)
            }
            Button { picking = true } label: { Label("Restore a backup", systemImage: "arrow.counterclockwise") }
            if let working { HStack(spacing: 10) { ProgressView(); Text(working).foregroundStyle(.secondary) } }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Backup")
        } footer: {
            Text("One file with your journals, to-dos, ideas, Feed and Discover. Save it outside this iPhone, for example in iCloud Drive. It is not locked: anyone who has it can read it. A restored backup is added to what is here.")
        }
        .disabled(working != nil)
        .task { audioSize = await Task.detached { [folder = AudioRecorder.recordingsDirectory()] in Backup.audioSize(in: folder) }.value }
        .fileMover(isPresented: $saving, file: made) { result in
            if case .success = result { message = "Saved." }
            clean()
        } onCancellation: { clean() }
        .background {
            // A view of its own: two file pickers on one view get in each other's way.
            Color.clear.fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result { open(url) }
            }
        }
        .alert("Restore this backup?", isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } }), presenting: opened) { backup in
            Button("Restore") { accept(backup.folder) }
            Button("Cancel", role: .cancel) { Backup.discard(backup.folder) }
        } message: { backup in
            let m = backup.manifest
            Text("Made on \(m.made.formatted(date: .long, time: .shortened)), with \(m.entries) \(m.entries == 1 ? "entry" : "entries")\(m.recordings == 0 ? " and no recordings" : ""). It is added to what is on this iPhone. What you deleted after it was made stays deleted.")
        }
    }

    private func make() {
        store.saveNow(); WorksStore.shared.saveNow(); AtlasStore.shared.saveNow(); DiscoverStore.shared.saveNow()
        let audio = withAudio ? AudioRecorder.recordingsDirectory() : nil
        let settings = UserDefaults.standard.dictionaryRepresentation().filter { Backup.keeps($0.key) }
        let entries = store.visibleJournals.count
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        run("Making the backup…") {
            try Backup.make(data: Backup.dataFolder, recordings: audio, settings: settings, entries: entries, version: version, into: FileManager.default.temporaryDirectory)
        } then: { made = $0; saving = true }
    }

    private func open(_ url: URL) {
        run("Reading the backup…") { try Backup.open(url) } then: { opened = $0 }
    }

    private func accept(_ folder: URL) {
        do {
            try Backup.accept(folder)
            message = "Almost done: close SlowClaw completely (swipe it away in the app switcher) and open it again. Then your backup is here."
        } catch { message = "The backup could not be kept: \(error.localizedDescription)" }
    }

    private func run<T>(_ what: String, _ job: @escaping () throws -> T, then done: @escaping (T) -> Void) {
        working = what
        message = nil
        Task {
            let result = await Task.detached { Result { try job() } }.value
            working = nil
            switch result {
            case .success(let value): done(value)
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    /// The mover took it, or it is not wanted.
    private func clean() {
        if let made { try? FileManager.default.removeItem(at: made) }
        made = nil
    }
}
